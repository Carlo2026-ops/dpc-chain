import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";
import { parseEther, type Address } from "viem";
import { buildTree } from "../scripts/lib/merkle.ts";

const DAY = 86_400n;
const MONTH = 30n * DAY;

describe("DPCVesting (team)", () => {
  async function setup() {
    const { viem, networkHelpers } = await network.connect();
    const wallets = await viem.getWalletClients();
    const publicClient = await viem.getPublicClient();
    const teamSafe = wallets[3].account.address;
    const start = BigInt(await networkHelpers.time.latest());
    const total = parseEther("2400");
    const vesting = await viem.deployContract("DPCVesting", [teamSafe, start, 12n * MONTH, 24n * MONTH, total]);
    await networkHelpers.setBalance(vesting.address, total);
    return { viem, networkHelpers, wallets, publicClient, teamSafe, start, total, vesting };
  }

  it("releases nothing before the 12-month cliff", async () => {
    const { vesting, networkHelpers, start } = await setup();
    await networkHelpers.time.increaseTo(start + 12n * MONTH - 10n);
    assert.equal(await vesting.read.releasable(), 0n);
    await assert.rejects(vesting.write.release(), /NothingToRelease/);
  });

  it("vests linearly over 24 months after the cliff, only to the team safe, callable by anyone", async () => {
    const { vesting, networkHelpers, start, total, publicClient, teamSafe, viem, wallets } = await setup();
    await networkHelpers.time.increaseTo(start + 24n * MONTH);
    const stranger = await viem.getContractAt("DPCVesting", vesting.address, { client: { wallet: wallets[9] } });
    await stranger.write.release();
    const got = await publicClient.getBalance({ address: teamSafe });
    const initial = parseEther("10000");
    const half = total / 2n;
    assert.ok(got - initial >= half && got - initial <= half + parseEther("0.01"), (got - initial).toString());
    await networkHelpers.time.increaseTo(start + 40n * MONTH);
    await vesting.write.release();
    assert.equal((await publicClient.getBalance({ address: teamSafe })) - initial, total);
    assert.equal(await publicClient.getBalance({ address: vesting.address }), 0n);
  });

  it("has no admin and rejects deposits", async () => {
    const { vesting, wallets } = await setup();
    const fns = (vesting.abi as { type: string; name?: string }[]).filter((f) => f.type === "function").map((f) => f.name);
    assert.deepEqual(fns.filter((n) => /owner|admin|withdraw|set/i.test(n!)), []);
    await assert.rejects(wallets[0].sendTransaction({ to: vesting.address, value: 1n }), /DepositsNotAccepted|revert/);
  });
});

describe("DPCPresaleDistributor (presale claims)", () => {
  async function setup() {
    const { viem, networkHelpers } = await network.connect();
    const wallets = await viem.getWalletClients();
    const publicClient = await viem.getPublicClient();
    const [adminW, , , treasury] = wallets;
    const now = BigInt(await networkHelpers.time.latest());
    const distributor = await viem.deployContract("DPCPresaleDistributor", [
      adminW.account.address, treasury.account.address, now + 3n * 365n * DAY, 2n * DAY,
    ]);
    await networkHelpers.setBalance(distributor.address, parseEther("1000"));
    const buyers = [wallets[5], wallets[6], wallets[7]].map((w) => w.account.address as Address);
    return { viem, networkHelpers, wallets, publicClient, distributor, buyers, treasury, now };
  }

  async function activate(distributor: any, networkHelpers: any, root: `0x${string}`) {
    await distributor.write.proposeRoot([root, "ipfs://ledger"]);
    await assert.rejects(distributor.write.activateRoot(), /TooEarly/);
    await networkHelpers.time.increase(Number(2n * DAY));
    await distributor.write.activateRoot();
  }

  it("pays buyers through a relayer after the 48h timelock, cumulatively and only once", async () => {
    const { distributor, networkHelpers, buyers, publicClient, viem, wallets } = await setup();
    const tree1 = buildTree([
      { account: buyers[0], amount: parseEther("100") },
      { account: buyers[1], amount: parseEther("50") },
    ]);
    await activate(distributor, networkHelpers, tree1.root);
    const relayer = await viem.getContractAt("DPCPresaleDistributor", distributor.address, { client: { wallet: wallets[9] } });
    const b0 = await publicClient.getBalance({ address: buyers[0] });
    await relayer.write.claimMany([tree1.claims.map((c) => c.account), tree1.claims.map((c) => c.amount), tree1.claims.map((c) => c.proof)]);
    assert.equal((await publicClient.getBalance({ address: buyers[0] })) - b0, parseEther("100"));
    await assert.rejects(relayer.write.claim([tree1.claims[0].account, tree1.claims[0].amount, tree1.claims[0].proof]), /NothingToClaim/);

    // Presale continues: buyer 0 bought more, buyer 2 is new.
    const tree2 = buildTree([
      { account: buyers[0], amount: parseEther("130") },
      { account: buyers[1], amount: parseEther("50") },
      { account: buyers[2], amount: parseEther("20") },
    ]);
    await activate(distributor, networkHelpers, tree2.root);
    await relayer.write.claim([tree2.claims[0].account, tree2.claims[0].amount, tree2.claims[0].proof]);
    assert.equal((await publicClient.getBalance({ address: buyers[0] })) - b0, parseEther("130"));
    assert.equal(await distributor.read.totalClaimed(), parseEther("180"));
  });

  it("rejects forged amounts and proofs", async () => {
    const { distributor, networkHelpers, buyers } = await setup();
    const tree = buildTree([{ account: buyers[0], amount: parseEther("10") }, { account: buyers[1], amount: parseEther("5") }]);
    await activate(distributor, networkHelpers, tree.root);
    await assert.rejects(distributor.write.claim([buyers[0], parseEther("11"), tree.claims[0].proof]), /InvalidProof/);
    await assert.rejects(distributor.write.claim([buyers[1], parseEther("10"), tree.claims[0].proof]), /InvalidProof/);
  });

  it("only the admin can propose or cancel, cancelled roots never activate", async () => {
    const { distributor, networkHelpers, wallets, viem, buyers } = await setup();
    const tree = buildTree([{ account: buyers[0], amount: 1n }]);
    const other = await viem.getContractAt("DPCPresaleDistributor", distributor.address, { client: { wallet: wallets[4] } });
    await assert.rejects(other.write.proposeRoot([tree.root, ""]), /OnlyAdmin/);
    await distributor.write.proposeRoot([tree.root, ""]);
    await distributor.write.cancelPendingRoot();
    await networkHelpers.time.increase(Number(3n * DAY));
    await assert.rejects(distributor.write.activateRoot(), /NoPendingRoot/);
  });

  it("cannot be emptied by the admin before the sweep date", async () => {
    const { distributor, networkHelpers, now, treasury, publicClient } = await setup();
    await assert.rejects(distributor.write.sweep(), /TooEarly/);
    await networkHelpers.time.increaseTo(now + 3n * 365n * DAY + 1n);
    const before = await publicClient.getBalance({ address: treasury.account.address });
    await distributor.write.sweep();
    assert.equal((await publicClient.getBalance({ address: treasury.account.address })) - before, parseEther("1000"));
  });
});

describe("DPCRouter deadlines", () => {
  it("rejects expired swaps and accepts valid ones", async () => {
    const { viem, networkHelpers } = await network.connect();
    const [w] = await viem.getWalletClients();
    const wdpc = await viem.deployContract("WDPC");
    const factory = await viem.deployContract("DPCDexFactory", [w.account.address]);
    const router = await viem.deployContract("DPCRouter", [factory.address, wdpc.address]);
    const token = await viem.deployContract("TestUSDC");
    await token.write.approve([router.address, 10n ** 30n]);
    const now = BigInt(await networkHelpers.time.latest());
    await router.write.addLiquidityNativeWithDeadline([token.address, 1_000n * 10n ** 6n, 0n, 0n, w.account.address, now + 600n], { value: parseEther("1000") });
    await assert.rejects(
      router.write.swapExactNativeForTokensWithDeadline([0n, token.address, w.account.address, now - 1n], { value: parseEther("1") }),
      /EXPIRED/,
    );
    await router.write.swapExactNativeForTokensWithDeadline([1n, token.address, w.account.address, now + 600n], { value: parseEther("1") });
  });
});
