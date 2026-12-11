// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {PayrollCode} from "./PayrollCode.sol";

/// A stream, as the payroll stores it.
struct Stream {
    address employer;
    address worker;
    uint256 rate;
    uint256 start;
    uint256 cliff;
    uint256 funded;
    uint256 withdrawn;
    uint256 ended;
    bool cancelled;
}

/// The payroll, as its ABI describes it. A stream is returned as nine words, the same bytes as the
/// struct above, which is all static.
interface IPayroll {
    function open(address worker, uint256 rate, uint256 start, uint256 cliff, uint256 amount)
        external
        returns (uint256);
    function top_up(uint256 streamId, uint256 amount) external;
    function top_up_many(uint256[] memory streamIds, uint256[] memory amounts) external;
    function withdraw(uint256 streamId) external returns (uint256);
    function cancel(uint256 streamId) external;
    function earned(uint256 streamId) external view returns (uint256);
    function withdrawable(uint256 streamId) external view returns (uint256);
    function runs_out(uint256 streamId) external view returns (uint256);
    function count() external view returns (uint256);
    function streams(uint256 streamId) external view returns (Stream memory);
}

/// A plain ERC-20 token that anyone can mint, with every balance and allowance in a whole slot.
contract HarnessToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) allowance[from][msg.sender] = allowed - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/// A person of their own, an employer or a worker, who calls the payroll for the harness and
/// reports whether the call went through rather than passing on a revert.
contract Actor {
    address internal immutable payroll;

    constructor(address payroll_, HarnessToken token) {
        payroll = payroll_;
        token.approve(payroll_, type(uint256).max);
    }

    function act(bytes calldata data) external returns (bool ok, bytes memory out) {
        (ok, out) = payroll.call(data);
    }
}

/// The cheat codes that set the block's time and the next call's sender, which hevm answers, and
/// Echidna and Medusa too.
interface Vm {
    function warp(uint256 time) external;
    function prank(address sender) external;
}

/// The payroll's compiled bytecode, deployed with a plain token, and a reference model of what a
/// stream earns, worked out its own way.
abstract contract PayrollHarness {
    Vm internal constant VM = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    uint256 internal constant SCALE = 1e18;
    uint256 internal constant MAX_FUNDED = type(uint128).max;
    uint256 internal constant MAX_TIME = type(uint64).max;

    HarnessToken internal immutable token;
    IPayroll internal immutable payroll;

    constructor() {
        token = new HarnessToken();
        bytes memory initcode = abi.encodePacked(PayrollCode.INITCODE, abi.encode(address(token)));
        address deployed;
        assembly {
            deployed := create(0, add(initcode, 0x20), mload(initcode))
        }
        require(deployed != address(0), "the payroll wasn't deployed");
        payroll = IPayroll(deployed);
    }

    /// What a stream has earned by time t, from the specification: nothing before its cliff, then
    /// rate times the seconds since its start, over SCALE and rounded down, up to its funds. The
    /// payroll works it out differently, by comparing the seconds elapsed with how long the funds
    /// last, so agreeing with this is evidence, not a tautology.
    function expected(uint256 rate, uint256 start, uint256 cliff, uint256 funded, uint256 t)
        internal
        pure
        returns (uint256)
    {
        if (t < cliff) return 0;
        uint256 elapsed = t - start;
        // A product past 2**256 means far more has accrued than any stream can hold. Dividing by
        // the rate, not the seconds, divides only by a constant when the proofs fix the rate.
        if (rate != 0 && elapsed > type(uint256).max / rate) return funded;
        uint256 accrued = rate * elapsed / SCALE;
        return accrued < funded ? accrued : funded;
    }
}
