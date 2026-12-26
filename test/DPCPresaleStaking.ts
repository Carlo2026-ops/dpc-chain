import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";
import { parseEther } from "viem";

const USDC = (value: bigint) => value * 10n ** 6n;
const MONTH = 30n * 24n * 60n * 60n;

describe("DPCPresaleStaking", () => {
  async function setup() {
    const { viem, networkHelpers } = await network.connect();
    const [owner, buyer, referrer, treasury, other] = await viem.getWalletClients();
    const usdc = await viem.deployContract("TestUSDC");
    const presale = await viem.deployContract("DPCPresaleStaking", [
      usdc.address,
      treasury.account.address,
      owner.account.address,
    ]);
    await usdc.write.mint([buyer.account.address, USDC(10_000_000n)]);
    const buyerUsdc = await viem.getContractAt("TestUSDC", usdc.address, { client: { wallet: buyer } });
    await buyerUsdc.write.approve([presale.address, USDC(10_000_000n)]);
    const buyerPresale = await viem.getContractAt("DPCPresaleStaking", presale.address, { client: { wallet: buyer } });
    const publicClient = await viem.getPublicClient();
    return { viem, networkHelpers, owner, buyer, referrer, treasury, other, usdc, presale, buyerPresale, publicClient };
  }

  it("rejects USDC tokens without 6 decimals", async () => {
    const { viem } = await network.connect();
    const [owner] = await viem.getWalletClients();
    const wrong = await viem.deployContract("TestToken", ["Eighteen", "E18"]);
    await assert.rejects(
      viem.deployContract("DPCPresaleStaking", [wrong.address, owner.account.address, owner.account.address]),
      /UnsupportedUsdcDecimals/,
    );
  });

  it("sells stage 1 at 0.008 USDC and pays the 25% referral directly", async () => {
    const { presale, buyerPresale, usdc, buyer, referrer, treasury } = await setup();
    await buyerPresale.write.buy([USDC(1_000n), referrer.account.address]);
    assert.equal(await presale.read.purchasedDpc([buyer.account.address]), parseEther("125000"));
    assert.equal(await usdc.read.balanceOf([referrer.account.address]), USDC(250n));
    assert.equal(await usdc.read.balanceOf([treasury.account.address]), USDC(750n));
    assert.equal(await presale.read.affiliateRewardsUsdc([referrer.account.address]), USDC(250n));
    assert.equal(await presale.read.currentStage(), 1n);
  });

  it("prices purchases across stage boundaries", async () => {
    const { presale, buyerPresale } = await setup();
    // Stage 1: 20M DPC * 0.008 = 160,000 USDC. Then 0.0085 USDC per DPC in stage 2.
    await buyerPresale.write.buy([USDC(160_000n + 8_500n), "0x0000000000000000000000000000000000000000"]);
    assert.equal(await presale.read.soldDpc(), parseEther("21000000"));
    assert.equal(await presale.read.currentStage(), 2n);
    assert.equal(await presale.read.stageSoldDpc([2n]), parseEther("1000000"));
  });

  it("charges only the USDC needed for the remaining supply", async () => {
    const { presale } = await setup();
    // Total presale value: sum over 50 stages of 20M DPC * price.
    let total = 0n;
    for (let stage = 1n; stage <= 50n; stage++) total += (parseEther("20000000") * (8_000n + (stage - 1n) * 500n)) / parseEther("1");
    const [dpc, , used] = await presale.read.quote([total + USDC(5_000n)]);
    assert.equal(dpc, parseEther("1000000000"));
    assert.equal(used, total);
  });

  it("refuses staking purchases that the reward pool cannot cover", async () => {
    const { buyerPresale } = await setup();
    await assert.rejects(
      buyerPresale.write.buyAndStake([USDC(100n), "0x0000000000000000000000000000000000000000"]),
      /InsufficientRewardPool/,
    );
  });

  it("reserves the full 12-month reward, stops accruing after the term and stays solvent", async () => {
    const { presale, buyerPresale, buyer, networkHelpers, publicClient } = await setup();
    const principal = parseEther("125"); // 1 USDC at stage 1 (test accounts hold 10,000 native)
    const maxReward = await presale.read.maxStakingRewardDpc([principal, 2_380n]);
    assert.ok(maxReward > principal * 11n && maxReward < principal * 12n, "≈1200% APY: reward ≈ 12x principal over 12 months");

    await presale.write.fundRewardPool({ value: maxReward });
    await buyerPresale.write.buyAndStake([USDC(1n), "0x0000000000000000000000000000000000000000"]);
    assert.equal(await presale.read.reservedRewardDpc(), maxReward);
    assert.equal(await presale.read.availableRewardPoolDpc(), 0n);

    // Pool fully reserved: next staking purchase must fail.
    await assert.rejects(
      buyerPresale.write.buyAndStake([USDC(1n), "0x0000000000000000000000000000000000000000"]),
      /InsufficientRewardPool/,
    );

    await networkHelpers.time.increase(Number(MONTH));
    const afterOneMonth = await presale.read.stakingRewardDpc([buyer.account.address]);
    assert.equal(afterOneMonth, (principal * 2_380n) / 10_000n);

    await networkHelpers.time.increase(Number(MONTH * 30n));
    assert.equal(await presale.read.stakingRewardDpc([buyer.account.address]), maxReward, "capped at 12 months");

    await presale.write.fundPrincipal({ value: principal });
    await presale.write.setClaimsEnabled([true]);
    const before = await publicClient.getBalance({ address: buyer.account.address });
    const hash = await buyerPresale.write.claimDpc();
    const receipt = await publicClient.waitForTransactionReceipt({ hash });
    const after = await publicClient.getBalance({ address: buyer.account.address });
    assert.equal(after - before + receipt.gasUsed * receipt.effectiveGasPrice, principal + maxReward);
    assert.equal(await publicClient.getBalance({ address: presale.address }), 0n);
    assert.equal(await presale.read.outstandingObligationsDpc(), 0n);
    await assert.rejects(buyerPresale.write.claimDpc(), /NothingToClaim/);
  });

  it("lets the owner withdraw only excess native DPC", async () => {
    const { presale, buyerPresale, owner } = await setup();
    await buyerPresale.write.buy([USDC(10n), "0x0000000000000000000000000000000000000000"]);
    const principal = parseEther("1250");
    await presale.write.fundPrincipal({ value: principal + parseEther("10") });
    assert.equal(await presale.read.excessNativeDpc(), parseEther("10"));
    await assert.rejects(
      presale.write.withdrawExcessNative([owner.account.address, parseEther("11")]),
      /InsufficientNativeBalance/,
    );
    await presale.write.withdrawExcessNative([owner.account.address, parseEther("10")]);
    assert.equal(await presale.read.excessNativeDpc(), 0n);

    await presale.write.fundRewardPool({ value: parseEther("5") });
    await presale.write.withdrawUnreservedRewardPool([owner.account.address, parseEther("5")]);
    assert.equal(await presale.read.rewardPoolDpc(), 0n);
  });

  it("blocks claims until enabled, self-referral and plain transfers", async () => {
    const { buyerPresale, buyer, presale, owner } = await setup();
    await buyerPresale.write.buy([USDC(10n), "0x0000000000000000000000000000000000000000"]);
    await assert.rejects(buyerPresale.write.claimDpc(), /ClaimsClosed/);
    await assert.rejects(buyerPresale.write.buy([USDC(10n), buyer.account.address]), /SelfReferral/);
    await assert.rejects(
      owner.sendTransaction({ to: presale.address, value: 1n }),
      /DirectTransferNotAllowed|revert/,
    );
  });
});
