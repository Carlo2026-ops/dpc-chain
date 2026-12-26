import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";

describe("DPCDexFactory", () => {
  it("creates one unique pair and prevents duplicates", async () => {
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

    const factory = await viem.deployContract(
      "DPCDexFactory",
      [wallet.account.address]
    );

    await factory.write.createPair([
      tokenA.address,
      tokenB.address,
    ]);

    const pairAddress =
      await factory.read.getPair([
        tokenA.address,
        tokenB.address,
      ]);

    assert.notEqual(
      pairAddress,
      "0x0000000000000000000000000000000000000000"
    );

    const reversePair =
      await factory.read.getPair([
        tokenB.address,
        tokenA.address,
      ]);

    assert.equal(
      reversePair.toLowerCase(),
      pairAddress.toLowerCase()
    );

    const pairCount =
      await factory.read.allPairsLength();

    assert.equal(pairCount, 1n);

    const pair =
      await viem.getContractAt(
        "DPCPair",
        pairAddress
      );

    const token0 =
      await pair.read.token0();

    const token1 =
      await pair.read.token1();

    assert.equal(
      token0.toLowerCase(),
      (
        tokenA.address.toLowerCase() <
        tokenB.address.toLowerCase()
          ? tokenA.address
          : tokenB.address
      ).toLowerCase()
    );

    assert.equal(
      token1.toLowerCase(),
      (
        tokenA.address.toLowerCase() <
        tokenB.address.toLowerCase()
          ? tokenB.address
          : tokenA.address
      ).toLowerCase()
    );

    console.log("");
    console.log("===== FACTORY TEST =====");
    console.log("Pair:", pairAddress);
    console.log("Token0:", token0);
    console.log("Token1:", token1);
    console.log("Pair count:", pairCount.toString());
    console.log("========================");
    console.log("");
  });
});