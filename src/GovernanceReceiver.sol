// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Action, MAX_ACTIONS} from "./Action.sol";
import {IAny2EVMMessageReceiver} from "./vendor/ccip/interfaces/IAny2EVMMessageReceiver.sol";
import {Client} from "./vendor/ccip/libraries/Client.sol";

/// @title GovernanceReceiver
/// @notice The side where decisions are carried out. It takes decisions only from one
/// GovernanceSender on one chain, through CCIP's router, and queues each for a delay in which a
/// guardian can cancel it. After the delay anyone can carry it out, with the actions that were
/// voted on. If a call fails, the decision is kept, and anyone can retry it, until it expires.
/// @dev The receiver governs itself: its delay and its guardian change only through a decision.
contract GovernanceReceiver is IAny2EVMMessageReceiver, IERC165, ReentrancyGuardTransient {
    /// @notice Where a decision stands.
    enum Status {
        Unknown,
        Queued,
        Executed,
        Failed,
        Cancelled,
        Expired
    }

    /// @notice A decision taken from CCIP: its proposal, the hash of its actions, when it may run,
    /// and when it expires.
    struct Decision {
        uint256 proposalId;
        bytes32 actionsHash;
        uint64 eta;
        uint64 expiresAt;
        Status status;
    }

    /// @notice The shortest delay there may be.
    uint64 public constant MIN_DELAY = 1 hours;
    /// @notice The longest delay there may be.
    uint64 public constant MAX_DELAY = 30 days;

    /// @notice CCIP's router on this chain, the only caller of ccipReceive.
    address public immutable router;
    /// @notice The CCIP selector of the chain the votes are held on.
    uint64 public immutable sourceChain;
    /// @notice The GovernanceSender on that chain.
    address public immutable sender;

    /// @notice How long a decision waits after it arrives before it may run.
    uint64 public delay;
    /// @notice Who may cancel a decision before it runs, besides the receiver itself.
    address public guardian;

    /// @notice The message that carried each proposal, so a proposal arrives once.
    mapping(uint256 proposalId => bytes32 messageId) public messageOfProposal;
    mapping(bytes32 messageId => Decision decision) private _decisions;

    /// @notice Emitted when a decision arrives, with the actions it carries.
    event DecisionQueued(
        bytes32 indexed messageId, uint256 indexed proposalId, uint64 eta, uint64 expiresAt, bytes payload
    );
    /// @notice Emitted when a decision arrives expired, or too late to wait out its delay before it
    /// expires. It's kept, and never runs.
    event DecisionExpired(bytes32 indexed messageId, uint256 indexed proposalId);
    /// @notice Emitted when a decision's actions all succeed.
    event DecisionExecuted(bytes32 indexed messageId, uint256 indexed proposalId);
    /// @notice Emitted when one of a decision's actions fails. None of them takes effect.
    event DecisionFailed(bytes32 indexed messageId, uint256 indexed proposalId, bytes reason);
    /// @notice Emitted when a decision is cancelled.
    event DecisionCancelled(bytes32 indexed messageId, uint256 indexed proposalId, address by);
    /// @notice Emitted when the delay changes.
    event DelaySet(uint64 delay);
    /// @notice Emitted when the guardian changes.
    event GuardianSet(address guardian);

    /// @notice An address given is zero, or the chain's selector is.
    error ZeroAddress();
    /// @notice The router has no code.
    error NotAContract(address account);
    /// @notice The delay is out of bounds.
    error BadDelay(uint64 delay);
    /// @notice Only CCIP's router delivers messages.
    error InvalidRouter(address caller);
    /// @notice The message isn't from the sender on the source chain.
    error UnknownSender(uint64 chain, bytes sender);
    /// @notice The message has already arrived.
    error AlreadyReceived(bytes32 messageId);
    /// @notice The proposal has already arrived, in another message.
    error DuplicateProposal(uint256 proposalId, bytes32 messageId);
    /// @notice The message carries tokens, or no actions, or too many.
    error BadMessage(bytes32 messageId);
    /// @notice The decision isn't in a state that allows this.
    error WrongStatus(bytes32 messageId, Status status);
    /// @notice The decision's delay hasn't passed.
    error TooEarly(bytes32 messageId, uint64 eta);
    /// @notice The actions given aren't the ones voted on.
    error WrongActions(bytes32 messageId);
    /// @notice The caller isn't the guardian or the receiver.
    error NotGuardian(address caller);
    /// @notice Only the receiver, through a decision, may call this.
    error OnlySelf(address caller);
    /// @notice One of a decision's actions failed, with its index and what it returned.
    error ActionFailed(uint256 index, bytes reason);

    /// @param router_ CCIP's router on this chain.
    /// @param sourceChain_ The CCIP selector of the chain the votes are held on.
    /// @param sender_ The GovernanceSender on that chain.
    /// @param delay_ How long a decision waits before it may run.
    /// @param guardian_ Who may cancel a decision, or the zero address for no one but the receiver.
    constructor(address router_, uint64 sourceChain_, address sender_, uint64 delay_, address guardian_) {
        if (router_ == address(0) || sender_ == address(0) || sourceChain_ == 0) revert ZeroAddress();
        if (router_.code.length == 0) revert NotAContract(router_);
        _checkDelay(delay_);
        router = router_;
        sourceChain = sourceChain_;
        sender = sender_;
        delay = delay_;
        guardian = guardian_;
    }

    /// @notice Takes ether for actions that send it.
    receive() external payable {}

    /// @notice Takes a decision from CCIP's router, and queues it, or records it as expired if it
    /// arrived too late to run. Everything else is refused.
    function ccipReceive(Client.Any2EVMMessage calldata message) external {
        if (msg.sender != router) revert InvalidRouter(msg.sender);
        if (
            message.sourceChainSelector != sourceChain || message.sender.length != 32
                || abi.decode(message.sender, (address)) != sender
        ) revert UnknownSender(message.sourceChainSelector, message.sender);
        bytes32 messageId = message.messageId;
        if (_decisions[messageId].status != Status.Unknown) revert AlreadyReceived(messageId);
        if (message.destTokenAmounts.length != 0) revert BadMessage(messageId);
        (uint256 proposalId, uint64 expiresAt, bytes memory payload) =
            abi.decode(message.data, (uint256, uint64, bytes));
        // Checked on arrival: the actions decode, and there are as many as a proposal may hold.
        Action[] memory actions = abi.decode(payload, (Action[]));
        if (actions.length == 0 || actions.length > MAX_ACTIONS) revert BadMessage(messageId);
        bytes32 earlier = messageOfProposal[proposalId];
        if (earlier != bytes32(0)) revert DuplicateProposal(proposalId, earlier);
        messageOfProposal[proposalId] = messageId;

        Decision storage decision = _decisions[messageId];
        decision.proposalId = proposalId;
        decision.actionsHash = keccak256(payload);
        decision.expiresAt = expiresAt;
        uint64 eta = uint64(block.timestamp) + delay;
        // A decision that arrives expired, or too late to wait out its delay before it expires,
        // could never run: it's recorded as expired.
        if (eta >= expiresAt) {
            decision.status = Status.Expired;
            emit DecisionExpired(messageId, proposalId);
            return;
        }
        decision.eta = eta;
        decision.status = Status.Queued;
        emit DecisionQueued(messageId, proposalId, eta, expiresAt, payload);
    }

    /// @notice Carries out a queued decision once its delay has passed, with the actions voted on.
    /// Anyone may call it. If an action fails, none takes effect, and the decision is kept to retry.
    /// @return ok Whether every action succeeded.
    function execute(bytes32 messageId, Action[] calldata actions) external nonReentrant returns (bool ok) {
        return _run(messageId, actions, Status.Queued);
    }

    /// @notice Tries a failed decision again, without a new vote, until it expires. Anyone may call it.
    /// @return ok Whether every action succeeded.
    function retry(bytes32 messageId, Action[] calldata actions) external nonReentrant returns (bool ok) {
        return _run(messageId, actions, Status.Failed);
    }

    /// @notice Cancels a decision that's queued or failed, and hasn't expired, so it never runs. Only the guardian, or the
    /// receiver through another decision, may cancel.
    function cancel(bytes32 messageId) external {
        if (msg.sender != guardian && msg.sender != address(this)) revert NotGuardian(msg.sender);
        Decision storage decision = _decisions[messageId];
        Status status = statusOf(messageId);
        if (status != Status.Queued && status != Status.Failed) revert WrongStatus(messageId, status);
        decision.status = Status.Cancelled;
        emit DecisionCancelled(messageId, decision.proposalId, msg.sender);
    }

    /// @notice Runs a decision's actions in order, all or none. Only the receiver calls it.
    function runActions(Action[] calldata actions) external {
        if (msg.sender != address(this)) revert OnlySelf(msg.sender);
        for (uint256 i; i < actions.length; ++i) {
            (bool ok, bytes memory reason) = actions[i].target.call{value: actions[i].value}(actions[i].data);
            if (!ok) revert ActionFailed(i, reason);
        }
    }

    /// @notice Sets the delay. Only through a decision.
    function setDelay(uint64 delay_) external {
        if (msg.sender != address(this)) revert OnlySelf(msg.sender);
        _checkDelay(delay_);
        delay = delay_;
        emit DelaySet(delay_);
    }

    /// @notice Sets the guardian, or the zero address for none. Only through a decision.
    function setGuardian(address guardian_) external {
        if (msg.sender != address(this)) revert OnlySelf(msg.sender);
        guardian = guardian_;
        emit GuardianSet(guardian_);
    }

    /// @notice Where a decision stands. A queued or failed decision past its expiry is Expired.
    function statusOf(bytes32 messageId) public view returns (Status) {
        Decision storage decision = _decisions[messageId];
        Status status = decision.status;
        if ((status == Status.Queued || status == Status.Failed) && block.timestamp >= decision.expiresAt) {
            return Status.Expired;
        }
        return status;
    }

    /// @notice A decision, as stored.
    function decisionOf(bytes32 messageId) external view returns (Decision memory) {
        return _decisions[messageId];
    }

    /// @notice The hash a decision's actions must have: of their ABI encoding.
    function hashActions(Action[] calldata actions) public pure returns (bytes32) {
        return keccak256(abi.encode(actions));
    }

    /// @inheritdoc IERC165
    function supportsInterface(bytes4 interfaceId) external pure returns (bool) {
        return interfaceId == type(IAny2EVMMessageReceiver).interfaceId || interfaceId == type(IERC165).interfaceId;
    }

    /// @dev Runs a decision that's in the status given, has waited its delay, hasn't expired, and
    /// has the actions voted on. It's marked executed before its actions are called, so they can't
    /// run it again, and failed if one of them fails.
    function _run(bytes32 messageId, Action[] calldata actions, Status from) private returns (bool ok) {
        Decision storage decision = _decisions[messageId];
        Status status = statusOf(messageId);
        if (status != from) revert WrongStatus(messageId, status);
        if (block.timestamp < decision.eta) revert TooEarly(messageId, decision.eta);
        if (hashActions(actions) != decision.actionsHash) revert WrongActions(messageId);
        uint256 proposalId = decision.proposalId;
        decision.status = Status.Executed;
        try this.runActions(actions) {
            emit DecisionExecuted(messageId, proposalId);
            return true;
        } catch (bytes memory reason) {
            decision.status = Status.Failed;
            emit DecisionFailed(messageId, proposalId, reason);
            return false;
        }
    }

    /// @dev Checks a delay is within bounds.
    function _checkDelay(uint64 delay_) private pure {
        if (delay_ < MIN_DELAY || delay_ > MAX_DELAY) revert BadDelay(delay_);
    }
}
