import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";

describe("DPCRouter", () => {
  it("wraps native DPC, adds liquidity and swaps native DPC for a token", async () => {
    const { viem } = await network.connect();

    const [wallet] =
      await viem.getWalletClients();
    const publicClient = await viem.getPublicClient();

    const token =
      await viem.deployContract(
        "TestToken",
        ["Test Token", "TST"]
      );

    const wdpc =
      await viem.deployContract(
        "WDPC"
      );

    const factory =
      await viem.deployContract(
        "DPCDexFactory",
        [wallet.account.address]
      );

    const router =
      await viem.deployContract(
        "DPCRouter",
        [
          factory.address,
          wdpc.address,
        ]
      );

    /*
     * Give the wallet a large amount of TST.
     */
    const tokenAmount =
      100_000n * 10n ** 18n;

    await token.write.approve([
      router.address,
      tokenAmount,
    ]);

    /*
     * Add 100,000 TST + 100 native DPC.
     *
     * The router wraps the native DPC
     * into WDPC automatically.
     */
    const nativeLiquidity =
      100n * 10n ** 18n;

    await router.write.addLiquidityNative([
      token.address,
      tokenAmount,
      0n,
      0n,
      wallet.account.address,
    ], {
      value: nativeLiquidity,
    });

    const pairAddress =
      await factory.read.getPair([
        token.address,
        wdpc.address,
      ]);

    assert.notEqual(
      pairAddress,
      "0x0000000000000000000000000000000000000000"
    );

    const pair =
      await viem.getContractAt(
        "DPCPair",
        pairAddress
      );

    const reserves =
      await pair.read.getReserves();

    assert.ok(
      reserves[0] > 0n,
      "Reserve 0 must exist"
    );

    assert.ok(
      reserves[1] > 0n,
      "Reserve 1 must exist"
    );

    /*
     * Verify WDPC supply.
     *
     * Native DPC was wrapped by the router.
     */
    const wdpcSupply =
      await wdpc.read.totalSupply();

    assert.equal(
      wdpcSupply,
      nativeLiquidity
    );

    /*
     * Verify the router owns the WDPC
     * only temporarily and the pair received it.
     */
    const pairWdpcBalance =
      await wdpc.read.balanceOf([
        pairAddress,
      ]);

    assert.equal(
      pairWdpcBalance,
      nativeLiquidity
    );

    /*
     * Swap 1 native DPC for TST.
     */
    const swapAmount =
      1n * 10n ** 18n;

    const tokenBalanceBefore =
      await token.read.balanceOf([
        wallet.account.address,
      ]);

    const expectedOut =
      await router.read.getAmountOut([
        swapAmount,
        nativeLiquidity,
        tokenAmount,
      ]);

    assert.ok(
      expectedOut > 0n,
      "Expected swap output must be greater than zero"
    );

    await router.write.swapExactNativeForTokens([
      0n,
      token.address,
      wallet.account.address,
    ], {
      value: swapAmount,
    });

    const tokenBalanceAfter =
      await token.read.balanceOf([
        wallet.account.address,
      ]);

    const received =
      tokenBalanceAfter -
      tokenBalanceBefore;

    assert.equal(
      received,
      expectedOut
    );

    /*
     * Native DPC remains the chain's native asset.
     * WDPC is only the DEX representation.
     */
    const routerWdpcBalance =
      await wdpc.read.balanceOf([
        router.address,
      ]);

    assert.equal(
      routerWdpcBalance,
      0n
    );

    const lpBalance = await pair.read.balanceOf([wallet.account.address]);
    await pair.write.approve([router.address, lpBalance]);
    const nativeBeforeRemoval = await publicClient.getBalance({
      address: wallet.account.address,
    });
    await router.write.removeLiquidityNative([
      token.address,
      lpBalance,
      0n,
      0n,
      wallet.account.address,
    ]);
    const nativeAfterRemoval = await publicClient.getBalance({
      address: wallet.account.address,
    });
    assert.ok(nativeAfterRemoval > nativeBeforeRemoval, "removing native liquidity should return DPC");
    assert.equal(await wdpc.read.balanceOf([router.address]), 0n);

    console.log("");
    console.log("===== NATIVE DPC ROUTER TEST =====");
    console.log(
      "Pair:",
      pairAddress
    );
    console.log(
      "Native DPC liquidity:",
      nativeLiquidity.toString()
    );
    console.log(
      "WDPC total supply:",
      wdpcSupply.toString()
    );
    console.log(
      "Swap input DPC:",
      swapAmount.toString()
    );
    console.log(
      "Expected TST:",
      expectedOut.toString()
    );
    console.log(
      "Received TST:",
      received.toString()
    );
    console.log(
      "Router WDPC balance:",
      routerWdpcBalance.toString()
    );
    console.log(
      "=================================="
    );
    console.log("");
  });
});
