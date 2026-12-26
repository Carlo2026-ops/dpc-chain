import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";
import { encodeFunctionData, parseEther, keccak256, encodeAbiParameters, pad, toHex, type Address } from "viem";

const TX_TYPES = {
  Transaction: [
    { name: "to", type: "address" },
    { name: "value", type: "uint256" },
    { name: "data", type: "bytes" },
    { name: "nonce", type: "uint256" },
    { name: "deadline", type: "uint256" },
  ],
} as const;

async function setup() {
  const { viem, networkHelpers } = await network.connect();
  const wallets = await viem.getWalletClients();
  const publicClient = await viem.getPublicClient();
  const owners = wallets.slice(1, 6);
  const multisig = await viem.deployContract("DPCMultisig", [owners.map((w) => w.account.address), 3n]);
  const chainId = await publicClient.getChainId();

  async function sign(signers: typeof owners, to: Address, value: bigint, data: `0x${string}`, deadline: bigint, msAddress: Address = multisig.address) {
    const nonce = (await publicClient.readContract({ address: msAddress, abi: multisig.abi, functionName: "nonce" })) as bigint;
    const sorted = [...signers].sort((a, b) => a.account.address.toLowerCase().localeCompare(b.account.address.toLowerCase()));
    return Promise.all(sorted.map((w) => w.signTypedData({
      account: w.account,
      domain: { name: "DPC Multisig", version: "1", chainId, verifyingContract: msAddress },
      types: TX_TYPES,
      primaryType: "Transaction",
      message: { to, value, data, nonce, deadline },
    })));
  }
  const deadline = async () => (await networkHelpers.time.latest()) + 3600;
  return { viem, networkHelpers, wallets, owners, multisig, publicClient, sign, deadline };
}

describe("DPCMultisig", () => {
  it("executes a native transfer with 3 of 5 sorted owner signatures and bumps the nonce", async () => {
    const { wallets, owners, multisig, publicClient, sign, deadline } = await setup();
    await wallets[0].sendTransaction({ to: multisig.address, value: parseEther("10") });
    const recipient = "0x00000000000000000000000000000000000000c1" as Address;
    const dl = BigInt(await deadline());
    const sigs = await sign(owners.slice(0, 3), recipient, parseEther("2"), "0x", dl);
    await multisig.write.execute([recipient, parseEther("2"), "0x", dl, sigs]);
    assert.equal(await publicClient.getBalance({ address: recipient }), parseEther("2"));
    assert.equal(await multisig.read.nonce(), 1n);
    await assert.rejects(multisig.write.execute([recipient, parseEther("2"), "0x", dl, sigs]), /NotAnOwner|SignersNotSorted/);
  });

  it("rejects too few, unsorted, duplicate and foreign signatures and expired deadlines", async () => {
    const { wallets, owners, multisig, sign, deadline, networkHelpers } = await setup();
    const to = "0x00000000000000000000000000000000000000c2" as Address;
    const dl = BigInt(await deadline());
    const two = await sign(owners.slice(0, 2), to, 0n, "0x", dl);
    await assert.rejects(multisig.write.execute([to, 0n, "0x", dl, two]), /NotEnoughSignatures/);
    const three = await sign(owners.slice(0, 3), to, 0n, "0x", dl);
    await assert.rejects(multisig.write.execute([to, 0n, "0x", dl, [three[2], three[1], three[0]]]), /SignersNotSorted/);
    await assert.rejects(multisig.write.execute([to, 0n, "0x", dl, [three[0], three[0], three[1]]]), /SignersNotSorted/);
    const foreign = await sign([wallets[0], owners[0], owners[1]], to, 0n, "0x", dl);
    await assert.rejects(multisig.write.execute([to, 0n, "0x", dl, foreign]), /NotAnOwner/);
    await networkHelpers.time.increase(7200);
    await assert.rejects(multisig.write.execute([to, 0n, "0x", dl, three]), /Expired/);
  });

  it("manages owners only through its own approved transactions", async () => {
    const { wallets, owners, multisig, sign, deadline } = await setup();
    await assert.rejects(multisig.write.changeThreshold([2n]), /OnlySelf/);
    const newOwner = wallets[7].account.address;
    const data = encodeFunctionData({ abi: multisig.abi, functionName: "addOwner", args: [newOwner, 4n] });
    const dl = BigInt(await deadline());
    await multisig.write.execute([multisig.address, 0n, data, dl, await sign(owners.slice(0, 3), multisig.address, 0n, data, dl)]);
    assert.equal(await multisig.read.isOwner([newOwner]), true);
    assert.equal(await multisig.read.threshold(), 4n);
    assert.equal(await multisig.read.ownerCount(), 6n);

    const remove = encodeFunctionData({ abi: multisig.abi, functionName: "removeOwner", args: [owners[0].account.address, 3n] });
    const dl2 = BigInt(await deadline());
    await multisig.write.execute([multisig.address, 0n, remove, dl2, await sign(owners.slice(1, 5), multisig.address, 0n, remove, dl2)]);
    assert.equal(await multisig.read.isOwner([owners[0].account.address]), false);
    assert.equal(await multisig.read.ownerCount(), 5n);
  });

  it("works when its runtime code and storage are placed directly at a genesis address", async () => {
    const { owners, multisig, publicClient, networkHelpers, sign, deadline, wallets } = await setup();
    const target = "0x00000000000000000000000000000000000D9C01" as Address;
    const code = await publicClient.getCode({ address: multisig.address });
    await networkHelpers.setCode(target, code!);
    // Rebuild storage exactly as the genesis builder does.
    const ownerList = owners.map((w) => w.account.address);
    const slot = (n: bigint) => pad(toHex(n), { size: 32 });
    await networkHelpers.setStorageAt(target, 0n, slot(BigInt(ownerList.length)));
    const base = BigInt(keccak256(slot(0n)));
    for (let i = 0; i < ownerList.length; i++) {
      await networkHelpers.setStorageAt(target, base + BigInt(i), pad(ownerList[i] as `0x${string}`, { size: 32 }));
      const mappingSlot = keccak256(encodeAbiParameters([{ type: "address" }, { type: "uint256" }], [ownerList[i], 1n]));
      await networkHelpers.setStorageAt(target, BigInt(mappingSlot), slot(1n));
    }
    await networkHelpers.setStorageAt(target, 2n, slot(3n));
    await wallets[0].sendTransaction({ to: target, value: parseEther("5") });

    const recipient = "0x00000000000000000000000000000000000000c3" as Address;
    const dl = BigInt(await deadline());
    const sigs = await sign(owners.slice(2, 5), recipient, parseEther("1"), "0x", dl, target);
    await wallets[0].writeContract({ address: target, abi: multisig.abi, functionName: "execute", args: [recipient, parseEther("1"), "0x", dl, sigs] });
    assert.equal(await publicClient.getBalance({ address: recipient }), parseEther("1"));
  });
});

describe("DPCSupplyLock (linear unlock into permanent DEX liquidity)", () => {
  const DAY = 24n * 60n * 60n;

  async function lockSetup() {
    const ctx = await setup();
    const { viem, networkHelpers, wallets } = ctx;
    const [admin, keeper] = wallets;
    const wdpc = await viem.deployContract("WDPC");
    const factory = await viem.deployContract("DPCDexFactory", [admin.account.address]);
    const router = await viem.deployContract("DPCRouter", [factory.address, wdpc.address]);
    const usdc = await viem.deployContract("TestUSDC");
    // Seed the DPC/USDC pool: 1,000 DPC : 1,000 USDC (price 1 USDC).
    await usdc.write.approve([router.address, 10n ** 30n]);
    await router.write.addLiquidityNative([usdc.address, 1_000n * 10n ** 6n, 0n, 0n, admin.account.address], { value: parseEther("1000") });
    const pairAddress = await factory.read.getPair([usdc.address, wdpc.address]);
    const pair = await viem.getContractAt("DPCPair", pairAddress);

    const start = BigInt(await networkHelpers.time.latest());
    const total = parseEther("3650"); // 1 DPC per day over 10 years
    const lock = await viem.deployContract("DPCSupplyLock", [admin.account.address, start, 3650n * DAY, total, DAY]);
    await networkHelpers.setBalance(lock.address, total);
    const keeperLock = await viem.getContractAt("DPCSupplyLock", lock.address, { client: { wallet: keeper } });
    return { ...ctx, admin, keeper, wdpc, factory, router, usdc, pair, lock, keeperLock, start, total };
  }

  async function reservesDpcUsdc(pair: any, wdpc: Address) {
    const [r0, r1] = await pair.read.getReserves();
    return (await pair.read.token0()).toLowerCase() === wdpc.toLowerCase() ? [r0, r1] : [r1, r0];
  }

  it("unlocks linearly and caps at the total", async () => {
    const { lock, networkHelpers, start, total } = await lockSetup();
    assert.equal(await lock.read.vestedAmount([start + 365n * DAY]), parseEther("365"));
    assert.equal(await lock.read.vestedAmount([start + 20_000n * DAY]), total);
    await networkHelpers.time.increaseTo(start + 10n * DAY);
    assert.equal(await lock.read.pendingRelease(), parseEther("10"));
  });

  it("can be configured once, only by the configurator", async () => {
    const { lock, keeperLock, router, usdc } = await lockSetup();
    await assert.rejects(keeperLock.write.release(), /NotConfigured/);
    await assert.rejects(keeperLock.write.configureMarket([router.address, usdc.address]), /OnlyConfigurator/);
    await lock.write.configureMarket([router.address, usdc.address]);
    await assert.rejects(lock.write.configureMarket([router.address, usdc.address]), /AlreadyConfigured/);
  });

  it("moves unlocked DPC plus deposited USDC into the pool without any approval and locks the LP forever", async () => {
    const { lock, keeperLock, router, usdc, pair, wdpc, networkHelpers, publicClient, total } = await lockSetup();
    await lock.write.configureMarket([router.address, usdc.address]);
    await usdc.write.transfer([lock.address, 10_000n * 10n ** 6n]); // e.g. presale proceeds from the treasury
    await networkHelpers.time.increase(Number(2n * DAY));
    const [dBefore, qBefore] = await reservesDpcUsdc(pair, wdpc.address);
    await keeperLock.write.release(); // anyone can trigger it
    const [dAfter, qAfter] = await reservesDpcUsdc(pair, wdpc.address);
    const released = await lock.read.released();
    assert.ok(released > parseEther("1.99") && released <= parseEther("2.01"), released.toString());
    assert.equal(dAfter - dBefore, released);
    assert.ok(qAfter - qBefore >= 1_990_000n && qAfter - qBefore <= 2_010_000n);
    assert.ok((await lock.read.lockedLiquidity()) > 0n);
    assert.equal(await publicClient.getBalance({ address: lock.address }), total - released);
    await assert.rejects(keeperLock.write.release(), /TooEarly/);
  });

  it("waits when no USDC is available to pair with", async () => {
    const { lock, keeperLock, router, usdc, networkHelpers } = await lockSetup();
    await lock.write.configureMarket([router.address, usdc.address]);
    await networkHelpers.time.increase(Number(2n * DAY));
    await assert.rejects(keeperLock.write.release(), /NothingToRelease/);
  });

  it("refuses to add liquidity at a manipulated price", async () => {
    const { lock, keeperLock, router, usdc, networkHelpers, admin } = await lockSetup();
    await lock.write.configureMarket([router.address, usdc.address]);
    await usdc.write.transfer([lock.address, 10_000n * 10n ** 6n]);
    await networkHelpers.time.increase(Number(2n * DAY));
    // Pump the DPC price by ~50% right before the release.
    await router.write.swapExactTokensForNative([300n * 10n ** 6n, 0n, usdc.address, admin.account.address]);
    await assert.rejects(keeperLock.write.release(), /PriceDeviation/);
  });

  it("rejects plain deposits", async () => {
    const { lock, wallets } = await lockSetup();
    await assert.rejects(wallets[0].sendTransaction({ to: lock.address, value: 1n }), /DepositsNotAccepted|revert/);
  });
});

describe("Multicall3", () => {
  it("aggregates reads", async () => {
    const { viem, multisig } = await setup();
    const mc = await viem.deployContract("Multicall3");
    const calls = [
      { target: multisig.address, allowFailure: false, callData: encodeFunctionData({ abi: multisig.abi, functionName: "threshold" }) },
      { target: multisig.address, allowFailure: true, callData: "0xdeadbeef" as `0x${string}` },
    ];
    const res = (await mc.simulate.aggregate3([calls])).result as { success: boolean; returnData: `0x${string}` }[];
    assert.equal(res[0].success, true);
    assert.equal(BigInt(res[0].returnData), 3n);
    assert.equal(res[1].success, false);
    assert.equal(await mc.read.getChainId(), BigInt(await (await viem.getPublicClient()).getChainId()));
  });
});
