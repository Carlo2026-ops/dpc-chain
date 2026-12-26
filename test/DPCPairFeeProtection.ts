import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";

describe("DPCPair fee protection", () => {
  it("keeps fee reserves outside AMM reserves and protects them from sync/skim", async () => {
    const { viem } = await network.connect();

    const [wallet] = await viem.getWalletClients();

    const tokenA = await viem.deployContract(
      "TestToken",
      ["Token A", "TKA"]
    );

    const tokenB = await viem.deployContract(
      "TestToken",
      ["Token B", "TKB"]
    );

    const pair = await viem.deployContract("DPCPair");

    await pair.write.initialize([
      tokenA.address,
      tokenB.address,
    ]);

    const liquidity =
      100_000n * 10n ** 18n;

    await tokenA.write.approve([
      pair.address,
      liquidity,
    ]);

    await tokenB.write.approve([
      pair.address,
      liquidity,
    ]);

    await pair.write.addLiquidity([
      liquidity,
      liquidity,
      wallet.account.address,
    ]);

    const swapInput =
      1_000n * 10n ** 18n;

    await tokenA.write.transfer([
      pair.address,
      swapInput,
    ]);

    const reservesBeforeSwap =
      await pair.read.getReserves();

    const reserve0Before =
      reservesBeforeSwap[0];

    const reserve1Before =
      reservesBeforeSwap[1];

    const amountOut =
      (
        swapInput * 9_970n * reserve1Before
      ) /
      (
        reserve0Before * 10_000n +
        swapInput * 9_970n
      );

    await pair.write.swap([
      0n,
      amountOut,
      wallet.account.address,
      "0x",
    ]);

    const totalFee =
      (swapInput * 30n) /
      10_000n;

    const liquidityFee =
      (totalFee * 12n) /
      30n;

    const treasuryFee =
      (totalFee * 6n) /
      30n;

    const communityFee =
      (totalFee * 6n) /
      30n;

    const developmentFee =
      totalFee -
      liquidityFee -
      treasuryFee -
      communityFee;

    const feeReserve0BeforeSync =
      (await pair.read.liquidityFeeReserve0()) +
      (await pair.read.treasuryFeeReserve0()) +
      (await pair.read.communityFeeReserve0()) +
      (await pair.read.developmentFeeReserve0());

    assert.equal(
      feeReserve0BeforeSync,
      totalFee,
      "Fee reserves must equal the total swap fee"
    );

    assert.equal(
      await pair.read.liquidityFeeReserve0(),
      liquidityFee
    );

    assert.equal(
      await pair.read.treasuryFeeReserve0(),
      treasuryFee
    );

    assert.equal(
      await pair.read.communityFeeReserve0(),
      communityFee
    );

    assert.equal(
      await pair.read.developmentFeeReserve0(),
      developmentFee
    );

    const balanceBeforeSync =
      await tokenA.read.balanceOf([
        pair.address,
      ]);

    const reservesBeforeSync =
      await pair.read.getReserves();

    assert.equal(
      balanceBeforeSync -
        reservesBeforeSync[0],
      totalFee,
      "Fee balance must remain outside the AMM reserve"
    );

    await pair.write.sync();

    const reservesAfterSync =
      await pair.read.getReserves();

    assert.equal(
      reservesAfterSync[0],
      reservesBeforeSync[0],
      "sync() must not absorb token0 fee reserves"
    );

    assert.equal(
      reservesAfterSync[1],
      reservesBeforeSync[1],
      "sync() must not change token1 AMM reserve"
    );

    const feeReserveBeforeSkim =
      await pair.read.liquidityFeeReserve0();

    const treasuryBeforeSkim =
      await pair.read.treasuryFeeReserve0();

    const communityBeforeSkim =
      await pair.read.communityFeeReserve0();

    const developmentBeforeSkim =
      await pair.read.developmentFeeReserve0();

    const balanceBeforeSkim =
      await tokenA.read.balanceOf([
        pair.address,
      ]);

    await pair.write.skim([
      wallet.account.address,
    ]);

    const balanceAfterSkim =
      await tokenA.read.balanceOf([
        pair.address,
      ]);

    assert.equal(
      balanceAfterSkim,
      balanceBeforeSkim,
      "skim() must not remove fee reserves"
    );

    assert.equal(
      await pair.read.liquidityFeeReserve0(),
      feeReserveBeforeSkim
    );

    assert.equal(
      await pair.read.treasuryFeeReserve0(),
      treasuryBeforeSkim
    );

    assert.equal(
      await pair.read.communityFeeReserve0(),
      communityBeforeSkim
    );

    assert.equal(
      await pair.read.developmentFeeReserve0(),
      developmentBeforeSkim
    );

    const finalReserves =
      await pair.read.getReserves();

    assert.equal(
      finalReserves[0],
      reservesBeforeSync[0],
      "Final AMM reserve must remain fee-exclusive"
    );

    console.log("");
    console.log("===== FEE PROTECTION TEST =====");
    console.log("Total fee:", totalFee.toString());
    console.log(
      "Liquidity fee:",
      liquidityFee.toString()
    );
    console.log(
      "Treasury fee:",
      treasuryFee.toString()
    );
    console.log(
      "Community fee:",
      communityFee.toString()
    );
    console.log(
      "Development fee:",
      developmentFee.toString()
    );
    console.log(
      "Fee reserve protected:",
      feeReserveBeforeSkim.toString()
    );
    console.log("===============================");
  });
});