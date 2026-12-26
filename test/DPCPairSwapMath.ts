import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";

const { viem } = await network.connect();

describe("DPCPair swap fee mathematics", async function () {
  it("separates gross input, AMM input and fee", async function () {
    const swapInput = 1_000n * 10n ** 18n;

    const fee =
      (swapInput * 30n) /
      10_000n;

    const ammInput =
      swapInput - fee;

    const liquidityFee =
      (fee * 12n) / 30n;

    const treasuryFee =
      (fee * 6n) / 30n;

    const communityFee =
      (fee * 6n) / 30n;

    const developmentFee =
      fee -
      liquidityFee -
      treasuryFee -
      communityFee;

    console.log("");
    console.log("===== SWAP FEE MATHEMATICS =====");
    console.log("Gross input:", swapInput.toString());
    console.log("Total fee:", fee.toString());
    console.log("AMM input:", ammInput.toString());
    console.log("Liquidity fee:", liquidityFee.toString());
    console.log("Treasury fee:", treasuryFee.toString());
    console.log("Community fee:", communityFee.toString());
    console.log("Development fee:", developmentFee.toString());
    console.log("Fee + AMM input:", (fee + ammInput).toString());
    console.log("================================");

    assert.equal(
      fee,
      3n * 10n ** 18n
    );

    assert.equal(
      ammInput,
      997n * 10n ** 18n
    );

    assert.equal(
      liquidityFee,
      1_200_000_000_000_000_000n
    );

    assert.equal(
      treasuryFee,
      600_000_000_000_000_000n
    );

    assert.equal(
      communityFee,
      600_000_000_000_000_000n
    );

    assert.equal(
      developmentFee,
      600_000_000_000_000_000n
    );

    assert.equal(
      fee + ammInput,
      swapInput
    );
  });
});
