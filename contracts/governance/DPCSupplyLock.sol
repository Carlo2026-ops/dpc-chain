// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

interface IDPCRouterForLock {
    function factory() external view returns (address);
    function wdpc() external view returns (address);
    function addLiquidityNative(
        address token,
        uint256 amountTokenDesired,
        uint256 amountTokenMin,
        uint256 amountNativeMin,
        address to
    ) external payable returns (uint256 amountToken, uint256 amountNative, uint256 liquidity);
}

interface IDPCFactoryForLock {
    function getPair(address tokenA, address tokenB) external view returns (address);
}

interface IDPCPairForLock {
    function token0() external view returns (address);
    function getReserves() external view returns (uint112, uint112, uint32);
    function price0CumulativeLast() external view returns (uint256);
    function price1CumulativeLast() external view returns (uint256);
}

/// @title DPCSupplyLock
/// @notice Holds locked native DPC that unlocks linearly over `duration` and is moved automatically
///         into DEX liquidity (DPC/quote pool, e.g. DPC/USDC.e). Nobody has to approve a release.
///
/// Launch configuration: 2,500,000,000 DPC in the genesis block, linear over 10 x 365 days
/// (≈ 684,931 DPC per day, 250,000,000 DPC per year).
///
/// How a release works (`release()`, callable by anyone, e.g. a keeper bot, at most once per `minInterval`):
///   1. Unlocked-but-not-yet-released DPC is paired with quote tokens (USDC.e) that were sent to this
///      contract (e.g. presale proceeds from the treasury) at the current pool ratio.
///   2. Both are added to the pool through the router. The LP tokens stay in this contract FOREVER
///      (there is no function to move them): the liquidity is permanently locked.
///   3. DPC without matching quote tokens simply waits for the next release.
///
/// Safety:
///   - The schedule, total and timing are immutable; no early withdrawal, no admin withdrawal.
///   - The only admin action is the one-time `configureMarket` by `configurator` (the multisig),
///     because router/quote token do not exist yet in the genesis block. It cannot be changed later.
///   - Price manipulation guard: the pool spot price must be within `MAX_DEVIATION_BPS` of the
///     time-weighted average price since the last observation (at least `minInterval` long).
///
/// Storage starts empty, so the runtime code (with immutables) can be placed into a genesis file.
contract DPCSupplyLock {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_DEVIATION_BPS = 1_000; // 10%
    uint256 public constant STALE_OBSERVATION = 7 days;

    address public immutable configurator;
    uint256 public immutable startTime;
    uint256 public immutable duration;
    uint256 public immutable totalLocked;
    uint256 public immutable minInterval;

    uint256 public released;          // slot 0
    address public router;            // slot 1
    address public quoteToken;        // slot 2
    address public pair;              // slot 3
    address public wdpc;              // slot 4
    uint256 public lastCumulative;    // slot 5
    uint256 public lastObservation;   // slot 6
    uint256 public lastRelease;       // slot 7
    bool private _releasing;          // slot 8

    event MarketConfigured(address router, address quoteToken, address pair);
    event ReleasedToLiquidity(uint256 dpcAmount, uint256 quoteAmount, uint256 liquidity, uint256 totalReleased);
    event ObservationRefreshed(uint256 cumulative, uint256 timestamp);

    error InvalidConfig();
    error OnlyConfigurator();
    error AlreadyConfigured();
    error NotConfigured();
    error NoPool();
    error TooEarly(uint256 nextAllowed);
    error PriceDeviation(uint256 spot, uint256 twap);
    error NothingToRelease();
    error DepositsNotAccepted();
    error Reentrancy();

    constructor(
        address configurator_,
        uint256 startTime_,
        uint256 duration_,
        uint256 totalLocked_,
        uint256 minInterval_
    ) payable {
        if (configurator_ == address(0) || duration_ == 0 || totalLocked_ == 0 || minInterval_ == 0) {
            revert InvalidConfig();
        }
        configurator = configurator_;
        startTime = startTime_;
        duration = duration_;
        totalLocked = totalLocked_;
        minInterval = minInterval_;
    }

    /// @dev Only the router may send native DPC back (refund of unused DPC when adding liquidity).
    receive() external payable {
        if (msg.sender != router || router == address(0)) revert DepositsNotAccepted();
    }

    // ------------------------------------------------------------------
    // Schedule
    // ------------------------------------------------------------------

    /// @notice DPC unlocked by `timestamp` (linear, capped at `totalLocked`).
    function vestedAmount(uint256 timestamp) public view returns (uint256) {
        if (timestamp <= startTime) return 0;
        uint256 elapsed = timestamp - startTime;
        if (elapsed >= duration) return totalLocked;
        return (totalLocked * elapsed) / duration;
    }

    /// @notice Unlocked DPC that has not been moved into the market yet.
    function pendingRelease() public view returns (uint256) {
        uint256 vested = vestedAmount(block.timestamp);
        return vested > released ? vested - released : 0;
    }

    /// @notice DPC still locked by the schedule.
    function stillLocked() external view returns (uint256) {
        return totalLocked - vestedAmount(block.timestamp);
    }

    // ------------------------------------------------------------------
    // One-time market configuration
    // ------------------------------------------------------------------

    /// @notice Sets the DEX router and quote token once. The pool must already have liquidity.
    function configureMarket(address router_, address quoteToken_) external {
        if (msg.sender != configurator) revert OnlyConfigurator();
        if (router != address(0)) revert AlreadyConfigured();
        if (router_ == address(0) || quoteToken_ == address(0)) revert InvalidConfig();

        address wdpc_ = IDPCRouterForLock(router_).wdpc();
        address pair_ = IDPCFactoryForLock(IDPCRouterForLock(router_).factory()).getPair(wdpc_, quoteToken_);
        if (pair_ == address(0)) revert NoPool();
        (uint112 r0, uint112 r1, ) = IDPCPairForLock(pair_).getReserves();
        if (r0 == 0 || r1 == 0) revert NoPool();

        router = router_;
        quoteToken = quoteToken_;
        pair = pair_;
        wdpc = wdpc_;
        IERC20(quoteToken_).forceApprove(router_, type(uint256).max);
        _observe();
        lastRelease = block.timestamp;
        emit MarketConfigured(router_, quoteToken_, pair_);
    }

    // ------------------------------------------------------------------
    // Release into liquidity
    // ------------------------------------------------------------------

    /// @notice Earliest timestamp at which `release()` may run again.
    function nextReleaseTime() public view returns (uint256) {
        return lastRelease + minInterval;
    }

    /// @notice Pool price of 1 DPC in quote units (UQ112x112) and reserves ordered (dpc, quote).
    function spotPrice() public view returns (uint256 price, uint256 reserveDpc, uint256 reserveQuote) {
        (uint112 r0, uint112 r1, ) = IDPCPairForLock(pair).getReserves();
        (reserveDpc, reserveQuote) = IDPCPairForLock(pair).token0() == wdpc ? (uint256(r0), uint256(r1)) : (uint256(r1), uint256(r0));
        if (reserveDpc == 0 || reserveQuote == 0) revert NoPool();
        price = (reserveQuote << 112) / reserveDpc;
    }

    /// @notice Time-weighted average price of DPC in quote units (UQ112x112) since the last observation.
    function twapPrice() public view returns (uint256) {
        uint256 elapsed = block.timestamp - lastObservation;
        if (elapsed == 0) revert TooEarly(lastObservation + 1);
        unchecked {
            return (_currentCumulative() - lastCumulative) / elapsed;
        }
    }

    /// @notice Moves all unlocked DPC that can be matched with quote tokens held here into the pool.
    function release() external returns (uint256 dpcAdded, uint256 quoteAdded, uint256 liquidity) {
        if (_releasing) revert Reentrancy();
        _releasing = true;
        if (router == address(0)) revert NotConfigured();
        if (block.timestamp < nextReleaseTime()) revert TooEarly(nextReleaseTime());

        (uint256 spot, uint256 reserveDpc, uint256 reserveQuote) = spotPrice();
        uint256 twap = twapPrice();
        uint256 diff = spot > twap ? spot - twap : twap - spot;
        if (diff * 10_000 > twap * MAX_DEVIATION_BPS) revert PriceDeviation(spot, twap);

        uint256 dpcAmount = pendingRelease();
        uint256 quoteBalance = IERC20(quoteToken).balanceOf(address(this));
        uint256 dpcCoverable = (quoteBalance * reserveDpc) / reserveQuote;
        if (dpcAmount > dpcCoverable) dpcAmount = dpcCoverable;
        if (dpcAmount > address(this).balance) dpcAmount = address(this).balance;
        uint256 quoteAmount = (dpcAmount * reserveQuote) / reserveDpc;
        if (dpcAmount == 0 || quoteAmount == 0) revert NothingToRelease();

        uint256 balanceBefore = address(this).balance;
        (quoteAdded, dpcAdded, liquidity) = IDPCRouterForLock(router).addLiquidityNative{value: dpcAmount}(
            quoteToken,
            quoteAmount,
            (quoteAmount * 99) / 100,
            (dpcAmount * 99) / 100,
            address(this)
        );
        // Refunds of unused DPC came back through receive(); account only what left the contract.
        dpcAdded = balanceBefore - address(this).balance;
        released += dpcAdded;
        lastRelease = block.timestamp;
        _observe();
        _releasing = false;
        emit ReleasedToLiquidity(dpcAdded, quoteAdded, liquidity, released);
    }

    /// @notice Restarts the price window when no release happened for `STALE_OBSERVATION`.
    function refreshObservation() external {
        if (router == address(0)) revert NotConfigured();
        if (block.timestamp < lastObservation + STALE_OBSERVATION) revert TooEarly(lastObservation + STALE_OBSERVATION);
        _observe();
        // A fresh window must be at least `minInterval` long before the next release.
        lastRelease = block.timestamp;
    }

    /// @notice LP tokens permanently locked in this contract.
    function lockedLiquidity() external view returns (uint256) {
        return IERC20(pair).balanceOf(address(this));
    }

    function _observe() internal {
        lastCumulative = _currentCumulative();
        lastObservation = block.timestamp;
        emit ObservationRefreshed(lastCumulative, block.timestamp);
    }

    /// @dev Cumulative DPC price (quote per DPC) including the time since the pair's last update.
    function _currentCumulative() internal view returns (uint256 cumulative) {
        IDPCPairForLock p = IDPCPairForLock(pair);
        bool dpcIsToken0 = p.token0() == wdpc;
        cumulative = dpcIsToken0 ? p.price0CumulativeLast() : p.price1CumulativeLast();
        (uint112 r0, uint112 r1, uint32 last) = p.getReserves();
        unchecked {
            uint32 elapsed = uint32(block.timestamp) - last;
            if (elapsed > 0 && r0 != 0 && r1 != 0) {
                uint256 price = dpcIsToken0 ? (uint256(r1) << 112) / r0 : (uint256(r0) << 112) / r1;
                cumulative += price * elapsed;
            }
        }
    }
}
