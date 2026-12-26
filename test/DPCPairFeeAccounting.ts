import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";

const { viem } = await network.connect();

describe("DPCPair fee reserve accounting", async function () {
  it("shows how fee balances relate to AMM reserves", async function () {
    const [wallet] = await viem.getWalletClients();
    const publicClient = await viem.getPublicClient();

    const tokenA = await viem.deployContract("TestToken", [
      "Test Token A",
      "TKA",
    ]);

    const tokenB = await viem.deployContract("TestToken", [
      "Test Token B",
      "TKB",
    ]);

    const pair = await viem.deployContract("DPCPair");

    await pair.write.initialize([
      tokenA.address,
      tokenB.address,
    ]);

    const liquidityAmount = 100_000n * 10n ** 18n;

    await tokenA.write.approve([
      pair.address,
      liquidityAmount,
    ]);

    await tokenB.write.approve([
      pair.address,
      liquidityAmount,
    ]);

    await pair.write.addLiquidity([
      liquidityAmount,
      liquidityAmount,
      wallet.account.address,
    ]);

    const reservesBefore = await pair.read.getReserves();

    console.log("Reserve A before:", reservesBefore[0].toString());
    console.log("Reserve B before:", reservesBefore[1].toString());

    const swapInput = 1_000n * 10n ** 18n;
    const fee = (swapInput * 30n) / 10_000n;

    const liquidityFee = (fee * 12n) / 30n;
    const treasuryFee = (fee * 6n) / 30n;
    const communityFee = (fee * 6n) / 30n;
    const developmentFee =
      fee -
      liquidityFee -
      treasuryFee -
      communityFee;

    const reserveIn = reservesBefore[0];
    const reserveOut = reservesBefore[1];

    const amountInAfterFee = swapInput - fee;

    const amountOut =
      (amountInAfterFee * reserveOut) /
      (reserveIn + amountInAfterFee);

    await tokenA.write.transfer([
      pair.address,
      swapInput,
    ]);

    await pair.write.swap([
      0n,
      amountOut,
      wallet.account.address,
      "0x",
    ]);

    const reservesAfter = await pair.read.getReserves();

    const balanceA = await tokenA.read.balanceOf([
      pair.address,
    ]);

    const balanceB = await tokenB.read.balanceOf([
      pair.address,
    ]);

    const liquidityReserveA =
      await pair.read.liquidityFeeReserve0();

    const treasuryReserveA =
      await pair.read.treasuryFeeReserve0();

    const communityReserveA =
      await pair.read.communityFeeReserve0();

    const developmentReserveA =
      await pair.read.developmentFeeReserve0();

    const totalFeeReserveA =
      liquidityReserveA +
      treasuryReserveA +
      communityReserveA +
      developmentReserveA;

    console.log("");
    console.log("===== FEE RESERVE ACCOUNTING =====");
    console.log("Swap input:", swapInput.toString());
    console.log("Total fee:", fee.toString());
    console.log("Liquidity fee:", liquidityFee.toString());
    console.log("Treasury fee:", treasuryFee.toString());
    console.log("Community fee:", communityFee.toString());
    console.log("Development fee:", developmentFee.toString());
    console.log("");
    console.log("Pair token A balance:", balanceA.toString());
    console.log("AMM reserve A:", reservesAfter[0].toString());
    console.log("Recorded fee reserves A:", totalFeeReserveA.toString());
    console.log(
      "Balance - reserve:",
      (balanceA - reservesAfter[0]).toString()
    );
    console.log("==================================");

    assert.equal(
      totalFeeReserveA,
      fee,
      "Fee reserve accounting must equal total fee"
    );

    assert.equal(
      balanceA - reservesAfter[0],
      totalFeeReserveA,
      "Fee balances must remain outside the AMM reserve"
    );
  });
});


