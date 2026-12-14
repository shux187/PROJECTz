// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Action, MAX_ACTIONS, MAX_PAYLOAD} from "./Action.sol";
import {IRouterClient} from "./vendor/ccip/interfaces/IRouterClient.sol";
import {Client} from "./vendor/ccip/libraries/Client.sol";

/// @title GovernanceSender
/// @notice The side where votes are held. A voter proposes actions for another chain, encoded once,
/// and the voters approve them. Once enough have, anyone can send the decision through Chainlink
/// CCIP to that chain's GovernanceReceiver, once, before it expires.
/// @dev The voters and the quorum are fixed when it's deployed. The owner only names the receiver
/// on each chain, and a proposal is tied to its chain's receiver when it's made.
contract GovernanceSender is Ownable2Step, ReentrancyGuardTransient {
    /// @notice Where a proposal stands.
    enum State {
        Unknown,
        Voting,
        Passed,
        Sent,
        Defeated,
        Expired
    }

    /// @notice A proposal: where it runs, when voting ends and when it expires, how many approve it,
    /// and its actions, encoded once.
    struct Proposal {
        uint64 chain;
        uint64 deadline;
        uint64 expiresAt;
        uint32 approvals;
        bool sent;
        address receiver;
        bytes payload;
    }

    /// @notice The gas the receiver gets to take a decision, which covers the largest one.
    uint256 public constant RECEIVE_GAS = 300_000;
    /// @notice The longest the voting period, or the validity, may be.
    uint64 public constant MAX_PERIOD = 365 days;

    /// @notice CCIP's router on this chain.
    IRouterClient public immutable router;
    /// @notice How many voters must approve a proposal.
    uint256 public immutable quorum;
    /// @notice How many voters there are.
    uint256 public immutable voterCount;
    /// @notice How long voting on a proposal lasts.
    uint64 public immutable votingPeriod;
    /// @notice How long after voting ends a passed decision may still be sent, and carried out.
    uint64 public immutable validity;

    /// @notice Whether an account is a voter.
    mapping(address account => bool voter) public isVoter;
    /// @notice The receiver on each chain.
    mapping(uint64 chain => address receiver) public receiverOf;
    /// @notice Whether a voter has approved a proposal.
    mapping(uint256 proposalId => mapping(address voter => bool approved)) public hasApproved;
    /// @notice How many proposals there are. Proposals are numbered from 1.
    uint256 public proposalCount;
    mapping(uint256 proposalId => Proposal proposal) private _proposals;

    /// @notice Emitted when a chain's receiver is named, or removed with the zero address.
    event ReceiverSet(uint64 indexed chain, address receiver);
    /// @notice Emitted when a proposal is made, with the receiver it's for and its actions as
    /// they'll be sent.
    event ProposalCreated(
        uint256 indexed proposalId,
        uint64 indexed chain,
        address indexed proposer,
        address receiver,
        uint64 deadline,
        uint64 expiresAt,
        bytes payload
    );
    /// @notice Emitted when a voter approves a proposal.
    event Approved(uint256 indexed proposalId, address indexed voter, uint256 approvals);
    /// @notice Emitted when a decision is sent.
    event DecisionSent(bytes32 indexed messageId, uint256 indexed proposalId, uint64 chain, uint256 fee);

    /// @notice An address given is zero.
    error ZeroAddress();
    /// @notice The router has no code.
    error NotAContract(address account);
    /// @notice The voters, the quorum or the periods are unworkable.
    error BadConfig();
    /// @notice The caller isn't a voter.
    error NotVoter(address account);
    /// @notice No receiver is named for the chain.
    error UnknownChain(uint64 chain);
    /// @notice The actions are empty, too many, too long, or one has no target.
    error BadActions();
    /// @notice There's no such proposal.
    error UnknownProposal(uint256 proposalId);
    /// @notice Voting on the proposal has ended.
    error VotingClosed(uint256 proposalId);
    /// @notice The voter has already approved the proposal.
    error AlreadyApproved(uint256 proposalId, address voter);
    /// @notice The proposal can't be sent: it hasn't passed, it's sent, or it's expired.
    error NotSendable(uint256 proposalId, State state);
    /// @notice The ether sent doesn't cover CCIP's fee.
    error InsufficientFee(uint256 fee, uint256 sent);
    /// @notice The ether left over couldn't be returned.
    error RefundFailed(address account, uint256 amount);

    /// @param router_ CCIP's router on this chain.
    /// @param voters The voters, each once.
    /// @param quorum_ How many must approve a proposal, more than half of them.
    /// @param votingPeriod_ How long voting lasts, up to a year.
    /// @param validity_ How long after voting ends a decision stays good, up to a year.
    /// @param owner_ Who names the receivers.
    constructor(
        IRouterClient router_,
        address[] memory voters,
        uint256 quorum_,
        uint64 votingPeriod_,
        uint64 validity_,
        address owner_
    ) Ownable(owner_) {
        if (address(router_) == address(0)) revert ZeroAddress();
        if (address(router_).code.length == 0) revert NotAContract(address(router_));
        if (
            quorum_ * 2 <= voters.length || quorum_ > voters.length || votingPeriod_ == 0 || validity_ == 0
                || votingPeriod_ > MAX_PERIOD || validity_ > MAX_PERIOD
        ) revert BadConfig();
        for (uint256 i; i < voters.length; ++i) {
            if (voters[i] == address(0)) revert ZeroAddress();
            if (isVoter[voters[i]]) revert BadConfig();
            isVoter[voters[i]] = true;
        }
        router = router_;
        quorum = quorum_;
        voterCount = voters.length;
        votingPeriod = votingPeriod_;
        validity = validity_;
    }

    /// @notice Names the receiver on a chain, or removes it with the zero address. Proposals already
    /// made keep the receiver they were made for.
    function setReceiver(uint64 chain, address receiver) external onlyOwner {
        if (chain == 0) revert UnknownChain(chain);
        receiverOf[chain] = receiver;
        emit ReceiverSet(chain, receiver);
    }

    /// @notice Proposes actions for a chain. They're encoded here, once, and those bytes are what the
    /// voters approve and what's sent.
    /// @return proposalId The proposal's number.
    function propose(uint64 chain, Action[] calldata actions) external returns (uint256 proposalId) {
        if (!isVoter[msg.sender]) revert NotVoter(msg.sender);
        address receiver = receiverOf[chain];
        if (receiver == address(0)) revert UnknownChain(chain);
        if (actions.length == 0 || actions.length > MAX_ACTIONS) revert BadActions();
        for (uint256 i; i < actions.length; ++i) {
            if (actions[i].target == address(0)) revert BadActions();
        }
        bytes memory payload = abi.encode(actions);
        if (payload.length > MAX_PAYLOAD) revert BadActions();
        proposalId = ++proposalCount;
        uint64 deadline = uint64(block.timestamp) + votingPeriod;
        uint64 expiresAt = deadline + validity;
        _proposals[proposalId] = Proposal({
            chain: chain,
            deadline: deadline,
            expiresAt: expiresAt,
            approvals: 0,
            sent: false,
            receiver: receiver,
            payload: payload
        });
        emit ProposalCreated(proposalId, chain, msg.sender, receiver, deadline, expiresAt, payload);
    }

    /// @notice Approves a proposal, while voting on it is open.
    function approve(uint256 proposalId) external {
        if (!isVoter[msg.sender]) revert NotVoter(msg.sender);
        Proposal storage proposal = _proposals[proposalId];
        if (proposal.deadline == 0) revert UnknownProposal(proposalId);
        if (block.timestamp >= proposal.deadline) revert VotingClosed(proposalId);
        if (hasApproved[proposalId][msg.sender]) revert AlreadyApproved(proposalId, msg.sender);
        hasApproved[proposalId][msg.sender] = true;
        uint32 approvals = ++proposal.approvals;
        emit Approved(proposalId, msg.sender, approvals);
    }

    /// @notice Sends a passed proposal's decision to its chain, paying CCIP's fee in ether. Anyone
    /// may send it, once. Ether over the fee is returned.
    /// @return messageId CCIP's ID for the message.
    function sendDecision(uint256 proposalId) external payable nonReentrant returns (bytes32 messageId) {
        State state = stateOf(proposalId);
        if (state != State.Passed) revert NotSendable(proposalId, state);
        Proposal storage proposal = _proposals[proposalId];
        proposal.sent = true;
        uint64 chain = proposal.chain;
        Client.EVM2AnyMessage memory message = _message(proposalId, proposal);
        uint256 fee = router.getFee(chain, message);
        if (msg.value < fee) revert InsufficientFee(fee, msg.value);
        messageId = router.ccipSend{value: fee}(chain, message);
        // The event needs the message's ID, which the router returns. The router is fixed when this
        // contract is deployed, and the proposal is marked sent before it's called.
        // forge-lint: disable-next-line(reentrancy-events)
        emit DecisionSent(messageId, proposalId, chain, fee);
        uint256 refund = msg.value - fee;
        if (refund > 0) {
            (bool ok,) = msg.sender.call{value: refund}("");
            if (!ok) revert RefundFailed(msg.sender, refund);
        }
    }

    /// @notice CCIP's fee, in ether, for sending a proposal's decision now.
    function quote(uint256 proposalId) external view returns (uint256 fee) {
        Proposal storage proposal = _proposals[proposalId];
        if (proposal.deadline == 0) revert UnknownProposal(proposalId);
        return router.getFee(proposal.chain, _message(proposalId, proposal));
    }

    /// @notice Where a proposal stands.
    function stateOf(uint256 proposalId) public view returns (State) {
        Proposal storage proposal = _proposals[proposalId];
        if (proposal.deadline == 0) return State.Unknown;
        if (proposal.sent) return State.Sent;
        bool passed = proposal.approvals >= quorum;
        if (passed) return block.timestamp < proposal.expiresAt ? State.Passed : State.Expired;
        return block.timestamp < proposal.deadline ? State.Voting : State.Defeated;
    }

    /// @notice A proposal, with its encoded actions.
    function proposalOf(uint256 proposalId) external view returns (Proposal memory) {
        return _proposals[proposalId];
    }

    /// @dev The message carrying a decision: its proposal's number, when it expires, and its actions,
    /// as encoded when it was proposed.
    function _message(uint256 proposalId, Proposal storage proposal)
        private
        view
        returns (Client.EVM2AnyMessage memory)
    {
        return Client.EVM2AnyMessage({
            receiver: abi.encode(proposal.receiver),
            data: abi.encode(proposalId, proposal.expiresAt, proposal.payload),
            tokenAmounts: new Client.EVMTokenAmount[](0),
            feeToken: address(0),
            extraArgs: Client._argsToBytes(
                Client.GenericExtraArgsV2({gasLimit: RECEIVE_GAS, allowOutOfOrderExecution: true})
            )
        });
    }
}
