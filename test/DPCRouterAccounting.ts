import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";

describe("DPCRouter accounting regressions", () => {
  it("orders liquidity, burns approved LP shares, and pays accrued fees", async () => {
    const { viem } = await network.connect();
    const [wallet, liquidityRecipient, treasuryRecipient, communityRecipient, developmentRecipient] =
      await viem.getWalletClients();

    const tokenA = await viem.deployContract("TestToken", ["Token A", "TKA"]);
    const tokenB = await viem.deployContract("TestToken", ["Token B", "TKB"]);
    const wdpc = await viem.deployContract("WDPC");
    const factory = await viem.deployContract("DPCDexFactory", [wallet.account.address]);
    const router = await viem.deployContract("DPCRouter", [factory.address, wdpc.address]);

    await factory.write.setFeeRecipients([
      liquidityRecipient.account.address,
      treasuryRecipient.account.address,
      communityRecipient.account.address,
      developmentRecipient.account.address,
    ]);

    const amountA = 10_000n * 10n ** 18n;
    const amountB = 20_000n * 10n ** 18n;
    await tokenA.write.approve([router.address, amountA]);
    await tokenB.write.approve([router.address, amountB]);
    await router.write.addLiquidityWithMin([
      tokenA.address,
      tokenB.address,
      amountA,
      amountB,
      amountA,
      amountB,
      wallet.account.address,
    ]);

    const pairAddress = await factory.read.getPair([tokenA.address, tokenB.address]);
    const pair = await viem.getContractAt("DPCPair", pairAddress);
    const token0 = await pair.read.token0();
    const reserves = await pair.read.getReserves();
    assert.equal(
      reserves[0],
      token0.toLowerCase() === tokenA.address.toLowerCase() ? amountA : amountB,
      "reserve0 must match the sorted token0 deposit",
    );
    assert.equal(
      reserves[1],
      token0.toLowerCase() === tokenA.address.toLowerCase() ? amountB : amountA,
      "reserve1 must match the sorted token1 deposit",
    );

    const amountIn = 100n * 10n ** 18n;
    await tokenA.write.approve([router.address, amountIn]);
    const reserveIn = token0.toLowerCase() === tokenA.address.toLowerCase() ? reserves[0] : reserves[1];
    const reserveOut = token0.toLowerCase() === tokenA.address.toLowerCase() ? reserves[1] : reserves[0];
    const expectedOut = await router.read.getAmountOut([amountIn, reserveIn, reserveOut]);
    await router.write.swapExactTokensForTokens([
      amountIn,
      expectedOut,
      tokenA.address,
      tokenB.address,
      wallet.account.address,
    ]);

    const fee = (amountIn * 30n) / 10_000n;
    const before = await Promise.all([
      tokenA.read.balanceOf([liquidityRecipient.account.address]),
      tokenA.read.balanceOf([treasuryRecipient.account.address]),
      tokenA.read.balanceOf([communityRecipient.account.address]),
      tokenA.read.balanceOf([developmentRecipient.account.address]),
    ]);
    await pair.write.claimFees();
    const after = await Promise.all([
      tokenA.read.balanceOf([liquidityRecipient.account.address]),
      tokenA.read.balanceOf([treasuryRecipient.account.address]),
      tokenA.read.balanceOf([communityRecipient.account.address]),
      tokenA.read.balanceOf([developmentRecipient.account.address]),
    ]);
    assert.equal(after[0] - before[0], (fee * 12n) / 30n);
    assert.equal(after[1] - before[1], (fee * 6n) / 30n);
    assert.equal(after[2] - before[2], (fee * 6n) / 30n);
    assert.equal(after[3] - before[3], fee - (fee * 12n) / 30n - (fee * 6n) / 30n - (fee * 6n) / 30n);

    const lpAmount = await pair.read.balanceOf([wallet.account.address]);
    await pair.write.approve([router.address, lpAmount]);
    await router.write.removeLiquidity([
      tokenA.address,
      tokenB.address,
      lpAmount,
      0n,
      0n,
      wallet.account.address,
    ]);
    assert.equal(await pair.read.balanceOf([pairAddress]), 0n, "router must not strand LP tokens in the pair");
    assert.equal(await pair.read.balanceOf([wallet.account.address]), 0n);
  });
});
