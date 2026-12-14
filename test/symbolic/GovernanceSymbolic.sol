// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {Action} from "../../src/Action.sol";
import {GovernanceReceiver} from "../../src/GovernanceReceiver.sol";
import {GovernanceSender} from "../../src/GovernanceSender.sol";
import {Client} from "../../src/vendor/ccip/libraries/Client.sol";
import {MockRouter} from "../mocks/MockRouter.sol";
import {Target} from "../mocks/Target.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 time) external;
    function deal(address account, uint256 balance) external;
}

/// @title GovernanceSymbolic
/// @notice Properties hevm proves on the compiled bytecode, for every input: who may deliver a
/// decision, when one may run, that a cancelled one never does, that only the actions voted on run,
/// and that a proposal passes only with a quorum. The constructor queues one decision, which hits
/// the target with tag 7, from proposal 1, at time 1,000,000: it may run from 1,003,600, an hour
/// later, until it expires at 1,864,000, ten days after it arrived.
contract GovernanceSymbolic {
    Vm internal constant VM = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    uint64 internal constant HOME = 16_015_286_601_757_825_753;
    uint64 internal constant REMOTE = 10_344_971_235_874_465_080;
    address internal constant SENDER = address(0x5E4D);
    address internal constant GUARDIAN = address(0x6A4D);
    uint64 internal constant START = 1_000_000;
    uint64 internal constant ETA = START + 1 hours;
    uint64 internal constant EXPIRES = START + 10 days;
    bytes32 internal constant QUEUED = keccak256("queued");

    MockRouter internal immutable router;
    GovernanceReceiver internal immutable receiver;
    Target internal immutable target;
    GovernanceSender internal immutable sender;
    address[3] internal voters = [address(0xA1), address(0xB2), address(0xC3)];

    constructor() {
        VM.warp(START);
        MockRouter router_ = new MockRouter(REMOTE, 0);
        GovernanceReceiver receiver_ = new GovernanceReceiver(address(router_), HOME, SENDER, 1 hours, GUARDIAN);
        Target target_ = new Target();
        router = router_;
        receiver = receiver_;
        target = target_;
        VM.prank(address(router_));
        receiver_.ccipReceive(_message(QUEUED, HOME, SENDER, 1, _hit(target_, 7)));
        // A sender, with three voters, two of whom must approve, voting for a day, and a decision
        // good for seven days after; and a proposal, made at the start.
        address[] memory list = new address[](3);
        (list[0], list[1], list[2]) = (voters[0], voters[1], voters[2]);
        GovernanceSender sender_ = new GovernanceSender(router_, list, 2, 1 days, 7 days, address(this));
        sender_.setReceiver(REMOTE, address(receiver_));
        VM.prank(voters[0]);
        sender_.propose(REMOTE, _hit(target_, 9));
        sender = sender_;
    }

    function IS_TEST() external pure returns (bool) {
        return true;
    }

    /// Only the router delivers: from any other caller, a message the router would take is refused.
    function check_onlyTheRouterDelivers(address caller) external {
        Client.Any2EVMMessage memory m = _message(keccak256("other"), HOME, SENDER, 2, _hit(target, 8));
        VM.prank(caller);
        try receiver.ccipReceive(m) {
            assert(caller == address(router));
        } catch {
            assert(caller != address(router));
        }
    }

    /// Only the governance's sender, on its chain, gets a decision in.
    function check_onlyTheSenderOnItsChainIsTaken(uint64 chain, address from) external {
        Client.Any2EVMMessage memory m = _message(keccak256("other"), chain, from, 2, _hit(target, 8));
        VM.prank(address(router));
        try receiver.ccipReceive(m) {
            assert(chain == HOME && from == SENDER);
            assert(receiver.statusOf(m.messageId) == GovernanceReceiver.Status.Queued);
        } catch {
            assert(chain != HOME || from != SENDER);
        }
    }

    /// A decision runs exactly when its delay has passed and it hasn't expired, and then only once.
    function check_aDecisionRunsOnlyInItsWindow(uint64 time) external {
        VM.warp(time);
        Action[] memory actions = _hit(target, 7);
        try receiver.execute(QUEUED, actions) returns (bool ok) {
            assert(ok);
            assert(time >= ETA && time < EXPIRES);
            assert(target.hits(7) == 1);
            assert(receiver.statusOf(QUEUED) == GovernanceReceiver.Status.Executed);
        } catch {
            assert(time < ETA || time >= EXPIRES);
            assert(target.hits(7) == 0);
        }
        try receiver.execute(QUEUED, actions) {
            assert(false);
        } catch {}
        assert(target.hits(7) <= 1);
    }

    /// Once the guardian cancels a decision, it never runs, whenever and however it's tried.
    function check_aCancelledDecisionNeverRuns(uint64 time, bool again) external {
        VM.prank(GUARDIAN);
        receiver.cancel(QUEUED);
        VM.warp(time);
        Action[] memory actions = _hit(target, 7);
        if (again) {
            try receiver.retry(QUEUED, actions) {
                assert(false);
            } catch {}
        } else {
            try receiver.execute(QUEUED, actions) {
                assert(false);
            } catch {}
        }
        assert(target.hits(7) == 0);
    }

    /// Only the guardian, or the receiver itself through a decision, cancels.
    function check_onlyTheGuardianCancels(address caller) external {
        VM.prank(caller);
        try receiver.cancel(QUEUED) {
            assert(caller == GUARDIAN || caller == address(receiver));
        } catch {
            assert(caller != GUARDIAN && caller != address(receiver));
        }
    }

    /// Only the actions voted on run: any other tag is refused.
    function check_onlyTheActionsVotedOnRun(uint256 tag) external {
        VM.warp(ETA);
        try receiver.execute(QUEUED, _hit(target, tag)) {
            assert(tag == 7);
        } catch {
            assert(tag != 7);
        }
    }

    /// A proposal passes, so its decision can be sent, only once two of three voters approve it,
    /// and only until it expires, when it's expired; a voter approves only while voting's open.
    function check_aProposalPassesOnlyWithAQuorum(bool a, bool b, bool c, uint64 later, uint64 wait) external {
        VM.warp(uint256(START) + later);
        uint256 approvals;
        bool[3] memory votes = [a, b, c];
        for (uint256 i; i < 3; ++i) {
            if (!votes[i]) continue;
            VM.prank(voters[i]);
            try sender.approve(1) {
                assert(later < 1 days);
                ++approvals;
            } catch {
                assert(later >= 1 days);
            }
        }
        // Then, any time later, it's passed only with a quorum and until it expires.
        uint256 at = uint256(later) + wait;
        VM.warp(uint256(START) + at);
        GovernanceSender.State state = sender.stateOf(1);
        assert((state == GovernanceSender.State.Passed) == (approvals >= 2 && at < 8 days));
        if (approvals >= 2 && at >= 8 days) assert(state == GovernanceSender.State.Expired);
        assert(state != GovernanceSender.State.Sent && state != GovernanceSender.State.Unknown);
    }

    function _hit(Target target_, uint256 tag) internal pure returns (Action[] memory actions) {
        actions = new Action[](1);
        actions[0] = Action({target: address(target_), value: 0, data: abi.encodeCall(Target.hit, (tag))});
    }

    function _message(bytes32 messageId, uint64 chain, address from, uint256 proposalId, Action[] memory actions)
        internal
        pure
        returns (Client.Any2EVMMessage memory)
    {
        return Client.Any2EVMMessage({
            messageId: messageId,
            sourceChainSelector: chain,
            sender: abi.encode(from),
            data: abi.encode(proposalId, EXPIRES, abi.encode(actions)),
            destTokenAmounts: new Client.EVMTokenAmount[](0)
        });
    }
}
