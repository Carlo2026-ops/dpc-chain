import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";

/*
 * Regression tests for the fee-reserve double counting bug:
 * accrued fees are held by the pair but are not AMM reserves. Before the fix,
 * _processSwap treated them as fresh swap input, so (a) a second swap in the
 * same direction booked old fees twice and broke solvency, and (b) anyone could
 * call swap() directly without sending tokens and take output "paid" with the
 * accrued fees.
 */
describe("DPCPair fee reserves are never reused as swap input", () => {
  const E18 = 10n ** 18n;

  async function setup() {
    const { viem } = await network.connect();
    const [wallet, attacker] = await viem.getWalletClients();
    const tokenA = await viem.deployContract("TestToken", ["Token A", "TKA"]);
    const tokenB = await viem.deployContract("TestToken", ["Token B", "TKB"]);
    const pair = await viem.deployContract("DPCPair");
    await pair.write.initialize([tokenA.address, tokenB.address]);
    const t0 = (await pair.read.token0()).toLowerCase() === tokenA.address.toLowerCase() ? tokenA : tokenB;
    const t1 = t0 === tokenA ? tokenB : tokenA;
    const liquidity = 100_000n * E18;
    await t0.write.approve([pair.address, liquidity]);
    await t1.write.approve([pair.address, liquidity]);
    await pair.write.addLiquidity([liquidity, liquidity, wallet.account.address]);
    return { viem, wallet, attacker, pair, t0, t1 };
  }

  const amountOut = (amountIn: bigint, rIn: bigint, rOut: bigint) => {
    const inWithFee = amountIn * 9_970n;
    return (inWithFee * rOut) / (rIn * 10_000n + inWithFee);
  };

  async function feeTotal0(pair: any) {
    return (await pair.read.liquidityFeeReserve0()) + (await pair.read.treasuryFeeReserve0()) +
      (await pair.read.communityFeeReserve0()) + (await pair.read.developmentFeeReserve0());
  }

  it("keeps balance == reserves + fees across repeated swaps in the same direction", async () => {
    const { pair, t0, wallet } = await setup();
    for (let i = 0; i < 5; i++) {
      const [r0, r1] = await pair.read.getReserves();
      const input = 1_000n * E18;
      const out = amountOut(input, r0, r1);
      await t0.write.transfer([pair.address, input]);
      await pair.write.swap([0n, out, wallet.account.address, "0x"]);

      const [n0] = await pair.read.getReserves();
      const fee = (input * 30n) / 10_000n;
      assert.equal(n0, r0 + input - fee, `swap ${i}: reserve0 must grow by the net input only`);
      const balance0 = await t0.read.balanceOf([pair.address]);
      assert.equal(balance0, n0 + (await feeTotal0(pair)), `swap ${i}: balance must equal reserves + fees`);
    }
  });

  it("rejects a swap that sends no tokens even when fees have accrued", async () => {
    const { viem, pair, t0, wallet, attacker } = await setup();
    const [r0, r1] = await pair.read.getReserves();
    const input = 10_000n * E18;
    await t0.write.transfer([pair.address, input]);
    await pair.write.swap([0n, amountOut(input, r0, r1), wallet.account.address, "0x"]);
    assert.ok((await feeTotal0(pair)) > 0n);

    const attackerPair = await viem.getContractAt("DPCPair", pair.address, { client: { wallet: attacker } });
    await assert.rejects(
      attackerPair.write.swap([0n, 1n * E18, attacker.account.address, "0x"]),
      /INSUFFICIENT_INPUT/,
    );
  });

  it("claimFees pays every bucket and leaves AMM reserves intact", async () => {
    const { viem, pair, t0, t1, wallet } = await setup();
    const factoryLike = await viem.deployContract("DPCDexFactory", [wallet.account.address]);
    // A pair deployed directly uses the deployer as factory; deploy a real one through the factory instead.
    await factoryLike.write.setFeeRecipients([
      "0x00000000000000000000000000000000000000a1",
      "0x00000000000000000000000000000000000000a2",
      "0x00000000000000000000000000000000000000a3",
      "0x00000000000000000000000000000000000000a4",
    ]);
    await factoryLike.write.createPair([t0.address, t1.address]);
    const realPairAddress = await factoryLike.read.getPair([t0.address, t1.address]);
    const realPair = await viem.getContractAt("DPCPair", realPairAddress);
    const liquidity = 50_000n * E18;
    await t0.write.approve([realPair.address, liquidity]);
    await t1.write.approve([realPair.address, liquidity]);
    await realPair.write.addLiquidity([liquidity, liquidity, wallet.account.address]);

    const token0 = (await realPair.read.token0()).toLowerCase() === t0.address.toLowerCase() ? t0 : t1;
    const token1 = token0 === t0 ? t1 : t0;
    for (let i = 0; i < 3; i++) {
      const [r0, r1] = await realPair.read.getReserves();
      const input = 2_000n * E18;
      await token0.write.transfer([realPair.address, input]);
      await realPair.write.swap([0n, amountOut(input, r0, r1), wallet.account.address, "0x"]);
    }
    const fees = await feeTotal0(realPair);
    await realPair.write.claimFees();
    const [r0After] = await realPair.read.getReserves();
    assert.equal(await token0.read.balanceOf([realPair.address]), r0After);
    const paid =
      (await token0.read.balanceOf(["0x00000000000000000000000000000000000000a1"])) +
      (await token0.read.balanceOf(["0x00000000000000000000000000000000000000a2"])) +
      (await token0.read.balanceOf(["0x00000000000000000000000000000000000000a3"])) +
      (await token0.read.balanceOf(["0x00000000000000000000000000000000000000a4"]));
    assert.equal(paid, fees);
    assert.equal(await token1.read.balanceOf(["0x00000000000000000000000000000000000000a1"]), 0n);
  });

  it("skim returns donated tokens but never accrued fees", async () => {
    const { pair, t0, t1, wallet } = await setup();
    const [r0, r1] = await pair.read.getReserves();
    const input = 1_000n * E18;
    await t0.write.transfer([pair.address, input]);
    await pair.write.swap([0n, amountOut(input, r0, r1), wallet.account.address, "0x"]);
    const fees = await feeTotal0(pair);

    const donation = 7n * E18;
    await t0.write.transfer([pair.address, donation]);
    const receiver = "0x00000000000000000000000000000000000000b1";
    await pair.write.skim([receiver]);
    assert.equal(await t0.read.balanceOf([receiver]), donation);
    assert.equal(await t1.read.balanceOf([receiver]), 0n);
    const [n0] = await pair.read.getReserves();
    assert.equal(await t0.read.balanceOf([pair.address]), n0 + fees);
  });
});
