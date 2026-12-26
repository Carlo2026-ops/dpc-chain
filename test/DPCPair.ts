import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";

describe("DPCPair", () => {
  it("creates ERC-20 LP liquidity and executes a 0.30% fee swap", async () => {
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

    const amount =
      100_000n * 10n ** 18n;

    await tokenA.write.approve([
      pair.address,
      amount,
    ]);

    await tokenB.write.approve([
      pair.address,
      amount,
    ]);

    await pair.write.addLiquidity([
      amount,
      amount,
      wallet.account.address,
    ]);

    const reservesAfterLiquidity =
      await pair.read.getReserves();

    assert.equal(
      reservesAfterLiquidity[0],
      amount
    );

    assert.equal(
      reservesAfterLiquidity[1],
      amount
    );

    /*
     * LP tokens are now real ERC-20 tokens.
     */
    const lpBalance =
      await pair.read.balanceOf([
        wallet.account.address,
      ]);

    assert.ok(
      lpBalance > 0n,
      "LP balance should be greater than zero"
    );

    /*
     * Minimum liquidity is permanently locked.
     */
    const deadAddress =
      await pair.read.DEAD();

    const deadBalance =
      await pair.read.balanceOf([
        deadAddress,
      ]);

    assert.equal(
      deadBalance,
      1_000n
    );

    const totalSupply =
      await pair.read.totalSupply();

    assert.equal(
      totalSupply,
      lpBalance + 1_000n
    );

    /*
     * 1,000 TKA enters the pool.
     */
    const swapInput =
      1_000n * 10n ** 18n;

    const reserve0Before =
      reservesAfterLiquidity[0];

    const reserve1Before =
      reservesAfterLiquidity[1];

    /*
     * 0.30% total swap fee.
     */
    const fee =
      (swapInput * 30n) /
      10_000n;

    assert.equal(
      fee,
      3n * 10n ** 18n
    );

    const amount0AfterFee =
      swapInput - fee;

    const amount1Out =
      (reserve1Before * amount0AfterFee) /
      (reserve0Before + amount0AfterFee);

    await tokenA.write.transfer([
      pair.address,
      swapInput,
    ]);

    await pair.write.swap([
      0n,
      amount1Out,
      wallet.account.address,
      "0x",
    ]);

    const reservesAfterSwap =
      await pair.read.getReserves();

    assert.ok(
      reservesAfterSwap[0] >
        reserve0Before
    );

    assert.ok(
      reservesAfterSwap[1] <
        reserve1Before
    );

    /*
     * Verify fee split.
     */
    const liquidityFee =
      await pair.read.liquidityFeeReserve0();

    const treasuryFee =
      await pair.read.treasuryFeeReserve0();

    const communityFee =
      await pair.read.communityFeeReserve0();

    const developmentFee =
      await pair.read.developmentFeeReserve0();

    assert.equal(
      liquidityFee,
      (fee * 40n) / 100n
    );

    assert.equal(
      treasuryFee,
      (fee * 20n) / 100n
    );

    assert.equal(
      communityFee,
      (fee * 20n) / 100n
    );

    assert.equal(
      developmentFee,
      fee -
        liquidityFee -
        treasuryFee -
        communityFee
    );

    const totalRecordedFees =
      liquidityFee +
      treasuryFee +
      communityFee +
      developmentFee;

    assert.equal(
      totalRecordedFees,
      fee
    );

    /*
     * Verify configured fee constants.
     */
    assert.equal(
      await pair.read.FEE_BPS(),
      30n
    );

    assert.equal(
      await pair.read.LIQUIDITY_FEE_BPS(),
      12n
    );

    assert.equal(
      await pair.read.TREASURY_FEE_BPS(),
      6n
    );

    assert.equal(
      await pair.read.COMMUNITY_FEE_BPS(),
      6n
    );

    assert.equal(
      await pair.read.DEVELOPMENT_FEE_BPS(),
      6n
    );

    console.log("");
    console.log("===== DPC PAIR TEST =====");
    console.log(
      "Initial reserve A:",
      reserve0Before.toString()
    );
    console.log(
      "Initial reserve B:",
      reserve1Before.toString()
    );
    console.log(
      "LP balance:",
      lpBalance.toString()
    );
    console.log(
      "Locked LP:",
      deadBalance.toString()
    );
    console.log(
      "Swap input:",
      swapInput.toString()
    );
    console.log(
      "Swap fee:",
      fee.toString()
    );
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
      "Output B:",
      amount1Out.toString()
    );
    console.log("=========================");
    console.log("");
  });
});