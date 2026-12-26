// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import "./DPCDexFactory.sol";
import "./DPCPair.sol";
import "./WDPC.sol";

contract DPCRouter is ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant FEE_BPS = 30;
    uint256 public constant FEE_DENOMINATOR = 10_000;

    DPCDexFactory public immutable factory;
    WDPC public immutable wdpc;

    constructor(
        address _factory,
        address _wdpc
    ) {
        require(
            _factory != address(0),
            "DPC Router: ZERO_FACTORY"
        );

        require(
            _wdpc != address(0),
            "DPC Router: ZERO_WDPC"
        );

        factory =
            DPCDexFactory(_factory);

        wdpc =
            WDPC(payable(_wdpc));
    }

    receive() external payable {
        require(
            msg.sender == address(wdpc),
            "DPC Router: DIRECT_DPC"
        );
    }

    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        address to
    )
        external
        nonReentrant
        returns (
            uint256 amountA,
            uint256 amountB,
            uint256 liquidity
        )
    {
        return _addLiquidity(tokenA, tokenB, amountADesired, amountBDesired, 0, 0, to);
    }

    function addLiquidityWithMin(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to
    ) external nonReentrant returns (uint256 amountA, uint256 amountB, uint256 liquidity) {
        return _addLiquidity(tokenA, tokenB, amountADesired, amountBDesired, amountAMin, amountBMin, to);
    }

    /// @notice `addLiquidityWithMin` that reverts once `deadline` has passed.
    function addLiquidityWithDeadline(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external nonReentrant returns (uint256 amountA, uint256 amountB, uint256 liquidity) {
        _ensure(deadline);
        return _addLiquidity(tokenA, tokenB, amountADesired, amountBDesired, amountAMin, amountBMin, to);
    }

    function _ensure(uint256 deadline) internal view {
        require(block.timestamp <= deadline, "DPC Router: EXPIRED");
    }

    function _addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to
    ) internal returns (uint256 amountA, uint256 amountB, uint256 liquidity) {
        require(
            to != address(0),
            "DPC Router: ZERO_TO"
        );

        address pair =
            factory.getPair(
                tokenA,
                tokenB
            );

        if (pair == address(0)) {
            pair =
                factory.createPair(
                    tokenA,
                    tokenB
                );
        }

        (amountA, amountB) =
            _optimalAmounts(
                pair,
                tokenA,
                tokenB,
                amountADesired,
                amountBDesired
            );

        require(amountA >= amountAMin, "DPC Router: AMOUNT_A_MIN");
        require(amountB >= amountBMin, "DPC Router: AMOUNT_B_MIN");

        IERC20(tokenA).safeTransferFrom(
            msg.sender,
            address(this),
            amountA
        );

        IERC20(tokenB).safeTransferFrom(
            msg.sender,
            address(this),
            amountB
        );

        (uint256 amount0, uint256 amount1) =
            tokenA == DPCPair(pair).token0()
                ? (amountA, amountB)
                : (amountB, amountA);

        IERC20(DPCPair(pair).token0()).forceApprove(pair, amount0);
        IERC20(DPCPair(pair).token1()).forceApprove(pair, amount1);

        liquidity =
            DPCPair(pair).addLiquidity(
                amount0,
                amount1,
                to
            );

        IERC20(DPCPair(pair).token0()).forceApprove(pair, 0);
        IERC20(DPCPair(pair).token1()).forceApprove(pair, 0);
    }

    function addLiquidityNative(address token, uint256 amountTokenDesired, uint256 amountTokenMin, uint256 amountNativeMin, address to) external payable nonReentrant returns (uint256 amountToken, uint256 amountNative, uint256 liquidity) {
        return _addLiquidityNative(token, amountTokenDesired, amountTokenMin, amountNativeMin, to);
    }

    /// @notice Same as `addLiquidityNative` but reverts once `deadline` (unix seconds) has passed.
    function addLiquidityNativeWithDeadline(address token, uint256 amountTokenDesired, uint256 amountTokenMin, uint256 amountNativeMin, address to, uint256 deadline) external payable nonReentrant returns (uint256 amountToken, uint256 amountNative, uint256 liquidity) {
        _ensure(deadline);
        return _addLiquidityNative(token, amountTokenDesired, amountTokenMin, amountNativeMin, to);
    }

    function _addLiquidityNative(address token, uint256 amountTokenDesired, uint256 amountTokenMin, uint256 amountNativeMin, address to) internal returns (uint256 amountToken, uint256 amountNative, uint256 liquidity) {
        require(
            msg.value > 0,
            "DPC Router: ZERO_NATIVE"
        );

        require(
            to != address(0),
            "DPC Router: ZERO_TO"
        );

        address pair =
            factory.getPair(
                token,
                address(wdpc)
            );

        if (pair == address(0)) {
            pair =
                factory.createPair(
                    token,
                    address(wdpc)
                );
        }

        (
            amountToken,
            amountNative
        ) =
            _optimalAmounts(
                pair,
                token,
                address(wdpc),
                amountTokenDesired,
                msg.value
            );

        require(
            amountToken >= amountTokenMin,
            "DPC Router: TOKEN_MIN"
        );

        require(
            amountNative >= amountNativeMin,
            "DPC Router: NATIVE_MIN"
        );

        IERC20(token).safeTransferFrom(
            msg.sender,
            address(this),
            amountToken
        );

        wdpc.deposit{
            value: amountNative
        }();

        (uint256 amount0, uint256 amount1) =
            token == DPCPair(pair).token0()
                ? (amountToken, amountNative)
                : (amountNative, amountToken);

        IERC20(DPCPair(pair).token0()).forceApprove(pair, amount0);
        IERC20(DPCPair(pair).token1()).forceApprove(pair, amount1);

        liquidity =
            DPCPair(pair).addLiquidity(
                amount0,
                amount1,
                to
            );

        IERC20(DPCPair(pair).token0()).forceApprove(pair, 0);
        IERC20(DPCPair(pair).token1()).forceApprove(pair, 0);

        if (msg.value > amountNative) {
            (bool success, ) =
                payable(msg.sender).call{
                    value:
                        msg.value -
                        amountNative
                }("");

            require(
                success,
                "DPC Router: REFUND_FAILED"
            );
        }
    }

    function removeLiquidity(address tokenA, address tokenB, uint256 liquidity, uint256 amountAMin, uint256 amountBMin, address to) external nonReentrant returns (uint256 amountA, uint256 amountB) {
        return _removeLiquidity(tokenA, tokenB, liquidity, amountAMin, amountBMin, to);
    }

    /// @notice Same as `removeLiquidity` but reverts once `deadline` (unix seconds) has passed.
    function removeLiquidityWithDeadline(address tokenA, address tokenB, uint256 liquidity, uint256 amountAMin, uint256 amountBMin, address to, uint256 deadline) external nonReentrant returns (uint256 amountA, uint256 amountB) {
        _ensure(deadline);
        return _removeLiquidity(tokenA, tokenB, liquidity, amountAMin, amountBMin, to);
    }

    function _removeLiquidity(address tokenA, address tokenB, uint256 liquidity, uint256 amountAMin, uint256 amountBMin, address to) internal returns (uint256 amountA, uint256 amountB) {
        require(
            to != address(0),
            "DPC Router: ZERO_TO"
        );

        address pair =
            factory.getPair(
                tokenA,
                tokenB
            );

        require(
            pair != address(0),
            "DPC Router: NO_PAIR"
        );

        (
            amountA,
            amountB
        ) =
            DPCPair(pair).removeLiquidity(
                liquidity,
                msg.sender,
                address(this)
            );

        if (tokenA != DPCPair(pair).token0()) {
            (amountA, amountB) =
                (amountB, amountA);
        }

        require(amountA >= amountAMin, "DPC Router: AMOUNT_A_MIN");
        require(amountB >= amountBMin, "DPC Router: AMOUNT_B_MIN");

        IERC20(tokenA).safeTransfer(
            to,
            amountA
        );

        IERC20(tokenB).safeTransfer(
            to,
            amountB
        );
    }

    function removeLiquidityNative(address token, uint256 liquidity, uint256 amountTokenMin, uint256 amountNativeMin, address to) external nonReentrant returns (uint256 amountToken, uint256 amountNative) {
        return _removeLiquidityNative(token, liquidity, amountTokenMin, amountNativeMin, to);
    }

    /// @notice Same as `removeLiquidityNative` but reverts once `deadline` (unix seconds) has passed.
    function removeLiquidityNativeWithDeadline(address token, uint256 liquidity, uint256 amountTokenMin, uint256 amountNativeMin, address to, uint256 deadline) external nonReentrant returns (uint256 amountToken, uint256 amountNative) {
        _ensure(deadline);
        return _removeLiquidityNative(token, liquidity, amountTokenMin, amountNativeMin, to);
    }

    function _removeLiquidityNative(address token, uint256 liquidity, uint256 amountTokenMin, uint256 amountNativeMin, address to) internal returns (uint256 amountToken, uint256 amountNative) {
        require(to != address(0), "DPC Router: ZERO_TO");
        address pair = factory.getPair(token, address(wdpc));
        require(pair != address(0), "DPC Router: NO_PAIR");

        (uint256 amount0, uint256 amount1) =
            DPCPair(pair).removeLiquidity(liquidity, msg.sender, address(this));

        if (token == DPCPair(pair).token0()) {
            (amountToken, amountNative) = (amount0, amount1);
        } else {
            (amountToken, amountNative) = (amount1, amount0);
        }

        require(amountToken >= amountTokenMin, "DPC Router: TOKEN_MIN");
        require(amountNative >= amountNativeMin, "DPC Router: NATIVE_MIN");

        IERC20(token).safeTransfer(to, amountToken);
        wdpc.withdraw(amountNative);

        (bool success, ) = payable(to).call{value: amountNative}("");
        require(success, "DPC Router: NATIVE_TRANSFER_FAILED");
    }

    function swapExactTokensForTokens(uint256 amountIn, uint256 amountOutMin, address tokenIn, address tokenOut, address to) external nonReentrant returns (uint256 amountOut) {
        return _swapExactTokensForTokens(amountIn, amountOutMin, tokenIn, tokenOut, to);
    }

    /// @notice Same as `swapExactTokensForTokens` but reverts once `deadline` (unix seconds) has passed.
    function swapExactTokensForTokensWithDeadline(uint256 amountIn, uint256 amountOutMin, address tokenIn, address tokenOut, address to, uint256 deadline) external nonReentrant returns (uint256 amountOut) {
        _ensure(deadline);
        return _swapExactTokensForTokens(amountIn, amountOutMin, tokenIn, tokenOut, to);
    }

    function _swapExactTokensForTokens(uint256 amountIn, uint256 amountOutMin, address tokenIn, address tokenOut, address to) internal returns (uint256 amountOut) {
        require(
            amountIn > 0,
            "DPC Router: ZERO_INPUT"
        );

        require(
            to != address(0),
            "DPC Router: ZERO_TO"
        );

        address pair =
            factory.getPair(
                tokenIn,
                tokenOut
            );

        require(
            pair != address(0),
            "DPC Router: NO_PAIR"
        );

        (
            uint256 reserveIn,
            uint256 reserveOut
        ) =
            _reserves(
                pair,
                tokenIn,
                tokenOut
            );

        amountOut =
            getAmountOut(
                amountIn,
                reserveIn,
                reserveOut
            );

        require(
            amountOut >= amountOutMin,
            "DPC Router: SLIPPAGE"
        );

        IERC20(tokenIn).safeTransferFrom(
            msg.sender,
            pair,
            amountIn
        );

        _executeSwap(
            pair,
            tokenIn,
            tokenOut,
            amountOut,
            to
        );
    }

    function swapExactNativeForTokens(uint256 amountOutMin, address tokenOut, address to) external payable nonReentrant returns (uint256 amountOut) {
        return _swapExactNativeForTokens(amountOutMin, tokenOut, to);
    }

    /// @notice Same as `swapExactNativeForTokens` but reverts once `deadline` (unix seconds) has passed.
    function swapExactNativeForTokensWithDeadline(uint256 amountOutMin, address tokenOut, address to, uint256 deadline) external payable nonReentrant returns (uint256 amountOut) {
        _ensure(deadline);
        return _swapExactNativeForTokens(amountOutMin, tokenOut, to);
    }

    function _swapExactNativeForTokens(uint256 amountOutMin, address tokenOut, address to) internal returns (uint256 amountOut) {
        require(
            msg.value > 0,
            "DPC Router: ZERO_NATIVE"
        );

        require(
            to != address(0),
            "DPC Router: ZERO_TO"
        );

        address pair =
            factory.getPair(
                address(wdpc),
                tokenOut
            );

        require(
            pair != address(0),
            "DPC Router: NO_PAIR"
        );

        wdpc.deposit{
            value: msg.value
        }();

        (
            uint256 reserveIn,
            uint256 reserveOut
        ) =
            _reserves(
                pair,
                address(wdpc),
                tokenOut
            );

        amountOut =
            getAmountOut(
                msg.value,
                reserveIn,
                reserveOut
            );

        require(
            amountOut >= amountOutMin,
            "DPC Router: SLIPPAGE"
        );

        IERC20(wdpc).safeTransfer(
            pair,
            msg.value
        );

        _executeSwap(
            pair,
            address(wdpc),
            tokenOut,
            amountOut,
            to
        );
    }

    function swapExactTokensForNative(uint256 amountIn, uint256 amountOutMin, address tokenIn, address to) external nonReentrant returns (uint256 amountOut) {
        return _swapExactTokensForNative(amountIn, amountOutMin, tokenIn, to);
    }

    /// @notice Same as `swapExactTokensForNative` but reverts once `deadline` (unix seconds) has passed.
    function swapExactTokensForNativeWithDeadline(uint256 amountIn, uint256 amountOutMin, address tokenIn, address to, uint256 deadline) external nonReentrant returns (uint256 amountOut) {
        _ensure(deadline);
        return _swapExactTokensForNative(amountIn, amountOutMin, tokenIn, to);
    }

    function _swapExactTokensForNative(uint256 amountIn, uint256 amountOutMin, address tokenIn, address to) internal returns (uint256 amountOut) {
        require(
            amountIn > 0,
            "DPC Router: ZERO_INPUT"
        );

        require(
            to != address(0),
            "DPC Router: ZERO_TO"
        );

        address pair =
            factory.getPair(
                tokenIn,
                address(wdpc)
            );

        require(
            pair != address(0),
            "DPC Router: NO_PAIR"
        );

        (
            uint256 reserveIn,
            uint256 reserveOut
        ) =
            _reserves(
                pair,
                tokenIn,
                address(wdpc)
            );

        amountOut =
            getAmountOut(
                amountIn,
                reserveIn,
                reserveOut
            );

        require(
            amountOut >= amountOutMin,
            "DPC Router: SLIPPAGE"
        );

        IERC20(tokenIn).safeTransferFrom(
            msg.sender,
            pair,
            amountIn
        );

        _executeSwap(
            pair,
            tokenIn,
            address(wdpc),
            amountOut,
            address(this)
        );

        wdpc.withdraw(
            amountOut
        );

        (bool success, ) =
            payable(to).call{
                value: amountOut
            }("");

        require(
            success,
            "DPC Router: DPC_TRANSFER_FAILED"
        );
    }

    function getAmountOut(
        uint256 amountIn,
        uint256 reserveIn,
        uint256 reserveOut
    )
        public
        pure
        returns (uint256 amountOut)
    {
        require(
            amountIn > 0,
            "DPC Router: ZERO_INPUT"
        );

        require(
            reserveIn > 0 &&
            reserveOut > 0,
            "DPC Router: NO_LIQUIDITY"
        );

        uint256 amountInWithFee =
            amountIn *
            (FEE_DENOMINATOR - FEE_BPS);

        uint256 numerator =
            amountInWithFee *
            reserveOut;

        uint256 denominator =
            reserveIn *
            FEE_DENOMINATOR +
            amountInWithFee;

        amountOut =
            numerator /
            denominator;
    }

    function _executeSwap(
        address pair,
        address,
        address tokenOut,
        uint256 amountOut,
        address to
    ) internal {
        address token0 =
            DPCPair(pair).token0();

        if (tokenOut == token0) {
            DPCPair(pair).swap(
                amountOut,
                0,
                to,
                ""
            );
        } else {
            DPCPair(pair).swap(
                0,
                amountOut,
                to,
                ""
            );
        }
    }

    function _reserves(
        address pair,
        address tokenIn,
        address tokenOut
    )
        internal
        view
        returns (
            uint256 reserveIn,
            uint256 reserveOut
        )
    {
        (
            uint112 reserve0,
            uint112 reserve1,

        ) =
            DPCPair(pair).getReserves();

        if (
            tokenIn ==
            DPCPair(pair).token0()
        ) {
            reserveIn =
                uint256(reserve0);
            reserveOut =
                uint256(reserve1);
        } else {
            reserveIn =
                uint256(reserve1);
            reserveOut =
                uint256(reserve0);
        }

        require(
            tokenOut ==
            (
                tokenIn ==
                DPCPair(pair).token0()
                    ? DPCPair(pair).token1()
                    : DPCPair(pair).token0()
            ),
            "DPC Router: INVALID_PAIR"
        );
    }

    function _optimalAmounts(
        address pair,
        address tokenA,
        address,
        uint256 amountADesired,
        uint256 amountBDesired
    )
        internal
        view
        returns (
            uint256 amountA,
            uint256 amountB
        )
    {
        (
            uint112 reserve0,
            uint112 reserve1,

        ) =
            DPCPair(pair).getReserves();

        if (
            reserve0 == 0 &&
            reserve1 == 0
        ) {
            return (
                amountADesired,
                amountBDesired
            );
        }

        require(reserve0 > 0 && reserve1 > 0, "DPC Router: INVALID_RESERVES");

        uint256 reserveA;
        uint256 reserveB;

        if (
            tokenA ==
            DPCPair(pair).token0()
        ) {
            reserveA =
                uint256(reserve0);
            reserveB =
                uint256(reserve1);
        } else {
            reserveA =
                uint256(reserve1);
            reserveB =
                uint256(reserve0);
        }

        uint256 amountBOptimal =
            (
                amountADesired *
                reserveB
            ) /
            reserveA;

        if (
            amountBOptimal <=
            amountBDesired
        ) {
            return (
                amountADesired,
                amountBOptimal
            );
        }

        uint256 amountAOptimal =
            (
                amountBDesired *
                reserveA
            ) /
            reserveB;

        return (
            amountAOptimal,
            amountBDesired
        );
    }
}
