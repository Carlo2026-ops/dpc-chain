// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

interface IDPCPairCallee {
    function dpcPairCall(
        address sender,
        uint256 amount0,
        uint256 amount1,
        bytes calldata data
    ) external;
}

interface IDPCFeeRecipients {
    function liquidityFeeRecipient() external view returns (address);
    function treasuryFeeRecipient() external view returns (address);
    function communityFeeRecipient() external view returns (address);
    function developmentFeeRecipient() external view returns (address);
}

contract DPCPair is ERC20, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant FEE_BPS = 30;
    uint256 public constant FEE_DENOMINATOR = 10_000;

    uint256 public constant LIQUIDITY_FEE_BPS = 12;
    uint256 public constant TREASURY_FEE_BPS = 6;
    uint256 public constant COMMUNITY_FEE_BPS = 6;
    uint256 public constant DEVELOPMENT_FEE_BPS = 6;

    uint256 public constant MINIMUM_LIQUIDITY = 1_000;

    address public immutable factory;

    address public token0;
    address public token1;

    uint112 private reserve0;
    uint112 private reserve1;
    uint32 private blockTimestampLast;

    uint256 public liquidityFeeReserve0;
    uint256 public liquidityFeeReserve1;

    uint256 public treasuryFeeReserve0;
    uint256 public treasuryFeeReserve1;

    uint256 public communityFeeReserve0;
    uint256 public communityFeeReserve1;

    uint256 public developmentFeeReserve0;
    uint256 public developmentFeeReserve1;

    bool public initialized;

    /// @notice Time-weighted price accumulators (UQ112x112 * seconds), Uniswap-V2 compatible.
    /// price0CumulativeLast accumulates reserve1/reserve0, price1CumulativeLast reserve0/reserve1.
    /// They are intended to wrap around; consumers must use unchecked subtraction.
    uint256 public price0CumulativeLast;
    uint256 public price1CumulativeLast;

    address public constant DEAD =
        address(0x000000000000000000000000000000000000dEaD);

    event Initialized(
        address indexed token0,
        address indexed token1
    );

    event LiquidityAdded(
        address indexed provider,
        uint256 amount0,
        uint256 amount1,
        uint256 liquidity
    );

    event LiquidityRemoved(
        address indexed provider,
        uint256 amount0,
        uint256 amount1,
        uint256 liquidity
    );

    event Swap(
        address indexed sender,
        uint256 amount0In,
        uint256 amount1In,
        uint256 amount0Out,
        uint256 amount1Out,
        address indexed to
    );

    event FeesAccrued(
        uint256 liquidity0,
        uint256 liquidity1,
        uint256 treasury0,
        uint256 treasury1,
        uint256 community0,
        uint256 community1,
        uint256 development0,
        uint256 development1
    );

    event FeesClaimed(
        address indexed liquidity,
        address indexed treasury,
        address indexed community,
        address development,
        uint256 amount0,
        uint256 amount1
    );

    modifier onlyFactory() {
        require(
            msg.sender == factory,
            "DPCPair: FORBIDDEN"
        );
        _;
    }

    constructor()
        ERC20("DPC DEX Liquidity", "DPC-LP")
    {
        factory = msg.sender;
    }

    function initialize(
        address _token0,
        address _token1
    ) external onlyFactory {
        require(
            !initialized,
            "DPCPair: INITIALIZED"
        );

        require(
            _token0 != address(0),
            "DPCPair: ZERO_TOKEN"
        );

        require(
            _token1 != address(0),
            "DPCPair: ZERO_TOKEN"
        );

        require(
            _token0 != _token1,
            "DPCPair: IDENTICAL"
        );

        token0 = _token0;
        token1 = _token1;
        initialized = true;

        emit Initialized(
            _token0,
            _token1
        );
    }

    function getReserves()
        external
        view
        returns (
            uint112,
            uint112,
            uint32
        )
    {
        return (
            reserve0,
            reserve1,
            blockTimestampLast
        );
    }

    function addLiquidity(
        uint256 amount0,
        uint256 amount1,
        address provider
    )
        external
        nonReentrant
        returns (uint256 liquidity)
    {
        require(
            initialized,
            "DPCPair: NOT_INITIALIZED"
        );

        require(
            provider != address(0),
            "DPCPair: ZERO_PROVIDER"
        );

        require(
            amount0 > 0 && amount1 > 0,
            "DPCPair: ZERO_AMOUNT"
        );

        IERC20(token0).safeTransferFrom(
            msg.sender,
            address(this),
            amount0
        );

        IERC20(token1).safeTransferFrom(
            msg.sender,
            address(this),
            amount1
        );

        uint256 balance0 =
            IERC20(token0).balanceOf(
                address(this)
            );

        uint256 balance1 =
            IERC20(token1).balanceOf(
                address(this)
            );

        uint256 feeReserve0 =
            liquidityFeeReserve0 +
            treasuryFeeReserve0 +
            communityFeeReserve0 +
            developmentFeeReserve0;

        uint256 feeReserve1 =
            liquidityFeeReserve1 +
            treasuryFeeReserve1 +
            communityFeeReserve1 +
            developmentFeeReserve1;

        require(
            balance0 >= feeReserve0 &&
            balance1 >= feeReserve1,
            "DPCPair: FEE_BALANCE_MISMATCH"
        );

        uint256 ammBalance0 =
            balance0 - feeReserve0;

        uint256 ammBalance1 =
            balance1 - feeReserve1;

        uint256 added0 =
            ammBalance0 - uint256(reserve0);

        uint256 added1 =
            ammBalance1 - uint256(reserve1);

        liquidity =
            _calculateLiquidity(
                added0,
                added1
            );

        require(
            liquidity > 0,
            "DPCPair: INSUFFICIENT_LIQUIDITY"
        );

        _mint(
            provider,
            liquidity
        );

        _update(
            ammBalance0,
            ammBalance1
        );

        emit LiquidityAdded(
            provider,
            added0,
            added1,
            liquidity
        );
    }

    function removeLiquidity(
        uint256 liquidity,
        address provider,
        address to
    )
        external
        nonReentrant
        returns (
            uint256 amount0,
            uint256 amount1
        )
    {
        require(
            initialized,
            "DPCPair: NOT_INITIALIZED"
        );

        require(
            provider != address(0),
            "DPCPair: ZERO_PROVIDER"
        );

        require(
            to != address(0),
            "DPCPair: ZERO_TO"
        );

        require(
            liquidity > 0,
            "DPCPair: ZERO_LIQUIDITY"
        );

        /*
         * The provider must authorize the caller when a router
         * or another approved contract removes liquidity.
         *
         * Direct removal by the provider itself is allowed.
         */
        if (msg.sender != provider) {
            uint256 allowed =
                allowance(provider, msg.sender);

            require(
                allowed >= liquidity,
                "DPCPair: LP_NOT_APPROVED"
            );

            _approve(
                provider,
                msg.sender,
                allowed - liquidity
            );
        }

        require(
            balanceOf(provider) >= liquidity,
            "DPCPair: NOT_ENOUGH_LP"
        );

        (
            uint256 ammBalance0,
            uint256 ammBalance1
        ) = _ammBalances();

        uint256 supply =
            totalSupply();

        amount0 =
            (liquidity * ammBalance0) /
            supply;

        amount1 =
            (liquidity * ammBalance1) /
            supply;

        require(
            amount0 > 0 && amount1 > 0,
            "DPCPair: INSUFFICIENT_OUTPUT"
        );

        _burn(
            provider,
            liquidity
        );

        IERC20(token0).safeTransfer(
            to,
            amount0
        );

        IERC20(token1).safeTransfer(
            to,
            amount1
        );

        _update(
            ammBalance0 - amount0,
            ammBalance1 - amount1
        );

        emit LiquidityRemoved(
            provider,
            amount0,
            amount1,
            liquidity
        );
    }
    function swap(
        uint256 amount0Out,
        uint256 amount1Out,
        address to,
        bytes calldata data
    )
        external
        nonReentrant
    {
        require(
            initialized,
            "DPCPair: NOT_INITIALIZED"
        );

        require(
            amount0Out > 0 ||
            amount1Out > 0,
            "DPCPair: INSUFFICIENT_OUTPUT"
        );

        require(
            to != address(0),
            "DPCPair: ZERO_TO"
        );

        require(
            to != token0 &&
            to != token1,
            "DPCPair: INVALID_TO"
        );

        uint112 _reserve0 = reserve0;
        uint112 _reserve1 = reserve1;

        require(
            amount0Out <
                uint256(_reserve0) &&
            amount1Out <
                uint256(_reserve1),
            "DPCPair: LIQUIDITY"
        );

        if (amount0Out > 0) {
            IERC20(token0).safeTransfer(
                to,
                amount0Out
            );
        }

        if (amount1Out > 0) {
            IERC20(token1).safeTransfer(
                to,
                amount1Out
            );
        }

        if (data.length > 0) {
            IDPCPairCallee(to).dpcPairCall(
                msg.sender,
                amount0Out,
                amount1Out,
                data
            );
        }

        _processSwap(
            _reserve0,
            _reserve1,
            amount0Out,
            amount1Out,
            to
        );
    }

    function _processSwap(
        uint112 _reserve0,
        uint112 _reserve1,
        uint256 amount0Out,
        uint256 amount1Out,
        address to
    ) internal {
        /*
         * Accrued fee buckets are held by the pair but are not part of
         * the AMM. They must be excluded here, otherwise previously
         * accrued fees would be counted again as swap input.
         */
        (
            uint256 balance0,
            uint256 balance1
        ) = _ammBalances();

        uint256 reserve0After =
            uint256(_reserve0) -
            amount0Out;

        uint256 reserve1After =
            uint256(_reserve1) -
            amount1Out;

        uint256 amount0In =
            balance0 > reserve0After
                ? balance0 - reserve0After
                : 0;

        uint256 amount1In =
            balance1 > reserve1After
                ? balance1 - reserve1After
                : 0;

        require(
            amount0In > 0 ||
            amount1In > 0,
            "DPCPair: INSUFFICIENT_INPUT"
        );

        uint256 fee0 =
            (amount0In * FEE_BPS) /
            FEE_DENOMINATOR;

        uint256 fee1 =
            (amount1In * FEE_BPS) /
            FEE_DENOMINATOR;

        _accrueFees(
            fee0,
            fee1
        );

        uint256 netAmount0In =
            amount0In - fee0;

        uint256 netAmount1In =
            amount1In - fee1;

        uint256 newReserve0 =
            reserve0After +
            netAmount0In;

        uint256 newReserve1 =
            reserve1After +
            netAmount1In;

        require(
            newReserve0 > 0 &&
            newReserve1 > 0,
            "DPCPair: INVALID_RESERVES"
        );

        require(
            newReserve0 *
            newReserve1 >=
            uint256(_reserve0) *
            uint256(_reserve1),
            "DPCPair: K"
        );

        _update(
            newReserve0,
            newReserve1
        );

        emit Swap(
            msg.sender,
            amount0In,
            amount1In,
            amount0Out,
            amount1Out,
            to
        );
    }
    function _calculateLiquidity(
        uint256 added0,
        uint256 added1
    )
        internal
        returns (uint256 liquidity)
    {
        if (totalSupply() == 0) {
            uint256 root =
                _sqrt(
                    added0 * added1
                );

            require(
                root > MINIMUM_LIQUIDITY,
                "DPCPair: MINIMUM_LIQUIDITY"
            );

            _mint(
                DEAD,
                MINIMUM_LIQUIDITY
            );

            liquidity =
                root -
                MINIMUM_LIQUIDITY;
        } else {
            uint256 liquidity0 =
                (added0 * totalSupply()) /
                uint256(reserve0);

            uint256 liquidity1 =
                (added1 * totalSupply()) /
                uint256(reserve1);

            liquidity =
                liquidity0 < liquidity1
                    ? liquidity0
                    : liquidity1;
        }
    }

    function _accrueFees(
        uint256 fee0,
        uint256 fee1
    ) internal {
        uint256 liquidity0 =
            (fee0 * LIQUIDITY_FEE_BPS) /
            FEE_BPS;

        uint256 liquidity1 =
            (fee1 * LIQUIDITY_FEE_BPS) /
            FEE_BPS;

        uint256 treasury0 =
            (fee0 * TREASURY_FEE_BPS) /
            FEE_BPS;

        uint256 treasury1 =
            (fee1 * TREASURY_FEE_BPS) /
            FEE_BPS;

        uint256 community0 =
            (fee0 * COMMUNITY_FEE_BPS) /
            FEE_BPS;

        uint256 community1 =
            (fee1 * COMMUNITY_FEE_BPS) /
            FEE_BPS;

        uint256 development0 =
            fee0 -
            liquidity0 -
            treasury0 -
            community0;

        uint256 development1 =
            fee1 -
            liquidity1 -
            treasury1 -
            community1;

        liquidityFeeReserve0 +=
            liquidity0;

        liquidityFeeReserve1 +=
            liquidity1;

        treasuryFeeReserve0 +=
            treasury0;

        treasuryFeeReserve1 +=
            treasury1;

        communityFeeReserve0 +=
            community0;

        communityFeeReserve1 +=
            community1;

        developmentFeeReserve0 +=
            development0;

        developmentFeeReserve1 +=
            development1;

        emit FeesAccrued(
            liquidity0,
            liquidity1,
            treasury0,
            treasury1,
            community0,
            community1,
            development0,
            development1
        );
    }

    function _ammBalances()
        internal
        view
        returns (
            uint256 balance0,
            uint256 balance1
        )
    {
        uint256 actual0 =
            IERC20(token0).balanceOf(
                address(this)
            );

        uint256 actual1 =
            IERC20(token1).balanceOf(
                address(this)
            );

        uint256 fees0 =
            liquidityFeeReserve0 +
            treasuryFeeReserve0 +
            communityFeeReserve0 +
            developmentFeeReserve0;

        uint256 fees1 =
            liquidityFeeReserve1 +
            treasuryFeeReserve1 +
            communityFeeReserve1 +
            developmentFeeReserve1;

        require(
            actual0 >= fees0 &&
            actual1 >= fees1,
            "DPCPair: FEE_BALANCE_MISMATCH"
        );

        balance0 = actual0 - fees0;
        balance1 = actual1 - fees1;
    }
    function _update(
        uint256 balance0,
        uint256 balance1
    ) internal {
        require(
            balance0 <= type(uint112).max,
            "DPCPair: OVERFLOW"
        );

        require(
            balance1 <= type(uint112).max,
            "DPCPair: OVERFLOW"
        );

        unchecked {
            uint32 timeElapsed = uint32(block.timestamp) - blockTimestampLast;
            if (timeElapsed > 0 && reserve0 != 0 && reserve1 != 0) {
                price0CumulativeLast += ((uint256(reserve1) << 112) / reserve0) * timeElapsed;
                price1CumulativeLast += ((uint256(reserve0) << 112) / reserve1) * timeElapsed;
            }
        }

        reserve0 =
            uint112(balance0);

        reserve1 =
            uint112(balance1);

        blockTimestampLast =
            uint32(block.timestamp);
    }

    function sync()
        external
        nonReentrant
    {
        (
            uint256 ammBalance0,
            uint256 ammBalance1
        ) = _ammBalances();

        _update(
            ammBalance0,
            ammBalance1
        );
    }

    function claimFees() external nonReentrant {
        IDPCFeeRecipients config = IDPCFeeRecipients(factory);
        address liquidityRecipient = config.liquidityFeeRecipient();
        address treasuryRecipient = config.treasuryFeeRecipient();
        address communityRecipient = config.communityFeeRecipient();
        address developmentRecipient = config.developmentFeeRecipient();

        require(
            liquidityRecipient != address(0) &&
            treasuryRecipient != address(0) &&
            communityRecipient != address(0) &&
            developmentRecipient != address(0),
            "DPCPair: FEE_RECIPIENTS_UNSET"
        );

        uint256 liquidity0 = liquidityFeeReserve0;
        uint256 liquidity1 = liquidityFeeReserve1;
        uint256 treasury0 = treasuryFeeReserve0;
        uint256 treasury1 = treasuryFeeReserve1;
        uint256 community0 = communityFeeReserve0;
        uint256 community1 = communityFeeReserve1;
        uint256 development0 = developmentFeeReserve0;
        uint256 development1 = developmentFeeReserve1;
        uint256 amount0 = liquidity0 + treasury0 + community0 + development0;
        uint256 amount1 = liquidity1 + treasury1 + community1 + development1;

        liquidityFeeReserve0 = 0;
        liquidityFeeReserve1 = 0;
        treasuryFeeReserve0 = 0;
        treasuryFeeReserve1 = 0;
        communityFeeReserve0 = 0;
        communityFeeReserve1 = 0;
        developmentFeeReserve0 = 0;
        developmentFeeReserve1 = 0;

        _pay(token0, liquidityRecipient, treasuryRecipient, communityRecipient, developmentRecipient,
            liquidity0, treasury0, community0, development0);
        _pay(token1, liquidityRecipient, treasuryRecipient, communityRecipient, developmentRecipient,
            liquidity1, treasury1, community1, development1);

        emit FeesClaimed(liquidityRecipient, treasuryRecipient, communityRecipient, developmentRecipient, amount0, amount1);
    }

    function _pay(
        address token,
        address liquidityRecipient,
        address treasuryRecipient,
        address communityRecipient,
        address developmentRecipient,
        uint256 liquidityAmount,
        uint256 treasuryAmount,
        uint256 communityAmount,
        uint256 developmentAmount
    ) internal {
        if (liquidityAmount > 0) IERC20(token).safeTransfer(liquidityRecipient, liquidityAmount);
        if (treasuryAmount > 0) IERC20(token).safeTransfer(treasuryRecipient, treasuryAmount);
        if (communityAmount > 0) IERC20(token).safeTransfer(communityRecipient, communityAmount);
        if (developmentAmount > 0) IERC20(token).safeTransfer(developmentRecipient, developmentAmount);
    }

    /// @notice Sends tokens that exceed AMM reserves plus accrued fees to `to`.
    function skim(
        address to
    )
        external
        nonReentrant
    {
        require(
            to != address(0),
            "DPCPair: ZERO_TO"
        );

        (
            uint256 ammBalance0,
            uint256 ammBalance1
        ) = _ammBalances();

        if (ammBalance0 > uint256(reserve0)) {
            IERC20(token0).safeTransfer(
                to,
                ammBalance0 - uint256(reserve0)
            );
        }

        if (ammBalance1 > uint256(reserve1)) {
            IERC20(token1).safeTransfer(
                to,
                ammBalance1 - uint256(reserve1)
            );
        }
    }

    function _sqrt(
        uint256 y
    )
        internal
        pure
        returns (uint256 z)
    {
        if (y > 3) {
            z = y;

            uint256 x =
                y / 2 + 1;

            while (x < z) {
                z = x;
                x =
                    (y / x + x) /
                    2;
            }
        } else if (y != 0) {
            z = 1;
        }
    }
}

