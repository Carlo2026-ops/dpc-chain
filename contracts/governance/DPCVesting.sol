// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title DPCVesting
/// @notice Native DPC vesting with a cliff followed by linear unlocking to an immutable beneficiary.
/// @dev Launch configuration for the team allocation: 250,000,000 DPC, 12-month cliff, then linear
///      over 24 months (fully vested 36 months after genesis). The beneficiary is the team safe.
///
///      - Everything is immutable: beneficiary, start, cliff, duration and total.
///      - `release()` is callable by anyone; funds can only go to `beneficiary`.
///      - No owner, no admin, no early withdrawal, no revocation.
///      - Storage starts empty (`released` in slot 0), so the runtime code can be placed in genesis.
contract DPCVesting {
    address public immutable beneficiary;
    uint256 public immutable start;
    uint256 public immutable cliffDuration;
    uint256 public immutable vestingDuration;
    uint256 public immutable totalAllocation;

    uint256 public released;

    event Released(address indexed beneficiary, uint256 amount, uint256 totalReleased);

    error InvalidConfig();
    error NothingToRelease();
    error TransferFailed();
    error DepositsNotAccepted();

    constructor(
        address beneficiary_,
        uint256 start_,
        uint256 cliffDuration_,
        uint256 vestingDuration_,
        uint256 totalAllocation_
    ) payable {
        if (beneficiary_ == address(0) || vestingDuration_ == 0 || totalAllocation_ == 0) revert InvalidConfig();
        beneficiary = beneficiary_;
        start = start_;
        cliffDuration = cliffDuration_;
        vestingDuration = vestingDuration_;
        totalAllocation = totalAllocation_;
    }

    receive() external payable {
        revert DepositsNotAccepted();
    }

    /// @notice Timestamp when the cliff ends and linear vesting begins.
    function cliffEnd() public view returns (uint256) {
        return start + cliffDuration;
    }

    /// @notice Total vested amount at `timestamp` (0 before the cliff, linear afterwards).
    function vestedAmount(uint256 timestamp) public view returns (uint256) {
        uint256 cliff = cliffEnd();
        if (timestamp < cliff) return 0;
        uint256 elapsed = timestamp - cliff;
        if (elapsed >= vestingDuration) return totalAllocation;
        return (totalAllocation * elapsed) / vestingDuration;
    }

    function releasable() public view returns (uint256) {
        uint256 amount = vestedAmount(block.timestamp) - released;
        uint256 balance = address(this).balance;
        return amount > balance ? balance : amount;
    }

    /// @notice Sends all currently vested DPC to the beneficiary.
    function release() external returns (uint256 amount) {
        amount = releasable();
        if (amount == 0) revert NothingToRelease();
        released += amount;
        (bool success, ) = payable(beneficiary).call{value: amount}("");
        if (!success) revert TransferFailed();
        emit Released(beneficiary, amount, released);
    }
}
