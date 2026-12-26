import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { network } from "hardhat";
import { recoverTypedDataAddress } from "viem";

describe("DPC escrow-backed USDC bridge", () => {
  it("requires a signer quorum, mints six-decimal USDC.e once, and releases only burned value", async () => {
    const { viem }: { viem: any } = await network.connect() as any;
    const wallets = await viem.getWalletClients();
    const owner = wallets[0];
    const operators = wallets.slice(1, 6).sort((a, b) => a.account.address.toLowerCase().localeCompare(b.account.address.toLowerCase()));
    const recipient = wallets[6].account.address;
    const baseRecipient = wallets[7].account.address;
    const baseChainId = 84532;
    const localChainId = await (await viem.getPublicClient()).getChainId();
    const amount = 25_000_000n;

    const usdc = await viem.deployContract("TestToken", ["Test USDC", "USDC"]);
    const vault = await viem.deployContract("BaseUSDCVault", [
      usdc.address,
      27272n,
      owner.account.address,
      operators.map((operator) => operator.account.address),
      3n,
    ]);
    const wrapped = await viem.deployContract("DPCWrappedUSDC", [
      BigInt(baseChainId),
      vault.address,
      owner.account.address,
      operators.map((operator) => operator.account.address),
      3n,
    ]);
    for (const operator of operators) {
      assert.equal(await wrapped.read.isSigner([operator.account.address]), true);
    }
    await vault.write.setDpcBridge([wrapped.address]);

    await usdc.write.approve([vault.address, amount]);
    await vault.write.deposit([amount, recipient]);
    assert.equal(await vault.read.nextDepositId(), 1n);

    const depositType = {
      Deposit: [
        { name: "depositId", type: "uint256" },
        { name: "amount", type: "uint256" },
        { name: "recipient", type: "address" },
        { name: "baseChainId", type: "uint256" },
        { name: "baseVault", type: "address" },
        { name: "token", type: "address" },
      ],
    } as const;
    const depositMessage = {
      depositId: 0n,
      amount,
      recipient,
      baseChainId: BigInt(baseChainId),
      baseVault: vault.address,
      token: wrapped.address,
    };
    const depositSignatures = await Promise.all(operators.slice(0, 3).map((operator) => operator.signTypedData({
      account: operator.account,
      domain: { name: "DPC Wrapped USDC", version: "1", chainId: localChainId, verifyingContract: wrapped.address },
      types: depositType,
      primaryType: "Deposit",
      message: depositMessage,
    })));
    const recovered = await Promise.all(depositSignatures.map((signature) => recoverTypedDataAddress({
      domain: { name: "DPC Wrapped USDC", version: "1", chainId: localChainId, verifyingContract: wrapped.address },
      types: depositType,
      primaryType: "Deposit",
      message: depositMessage,
      signature,
    })));
    assert.deepEqual(
      recovered.map((address) => address.toLowerCase()),
      operators.slice(0, 3).map((operator) => operator.account.address.toLowerCase()),
    );

    await assert.rejects(
      wrapped.write.claimFromBase([0n, amount, recipient, depositSignatures.slice(0, 2)]),
      /QUORUM_NOT_MET/,
    );
    await wrapped.write.claimFromBase([0n, amount, recipient, depositSignatures]);
    assert.equal(await wrapped.read.decimals(), 6);
    assert.equal(await wrapped.read.balanceOf([recipient]), amount);
    assert.equal(await usdc.read.balanceOf([vault.address]), amount);

    await assert.rejects(
      wrapped.write.claimFromBase([0n, amount, recipient, depositSignatures]),
      /DEPOSIT_ALREADY_CLAIMED/,
    );

    const ackType = {
      MintAck: [
        { name: "depositId", type: "uint256" },
        { name: "baseChainId", type: "uint256" },
        { name: "dpcChainId", type: "uint256" },
        { name: "dpcBridge", type: "address" },
        { name: "vault", type: "address" },
      ],
    } as const;
    const ackMessage = {
      depositId: 0n,
      baseChainId: BigInt(localChainId),
      dpcChainId: 27272n,
      dpcBridge: wrapped.address,
      vault: vault.address,
    };
    const ackSignatures = await Promise.all(operators.slice(0, 3).map((operator) => operator.signTypedData({
      account: operator.account,
      domain: { name: "DPC Base USDC Vault", version: "1", chainId: localChainId, verifyingContract: vault.address },
      types: ackType,
      primaryType: "MintAck",
      message: ackMessage,
    })));
    await vault.write.confirmDepositMinted([0n, ackSignatures]);
    assert.equal(await vault.read.depositMintConfirmed([0n]), true);

    const recipientWallet = await viem.getWalletClient(recipient);
    const recipientWrapped = await viem.getContractAt("DPCWrappedUSDC", wrapped.address, { client: { wallet: recipientWallet } });
    await recipientWrapped.write.requestWithdrawal([amount, baseRecipient]);
    assert.equal(await wrapped.read.totalSupply(), 0n);
    const withdrawalType = {
      Withdrawal: [
        { name: "withdrawalId", type: "uint256" },
        { name: "amount", type: "uint256" },
        { name: "recipient", type: "address" },
        { name: "dpcChainId", type: "uint256" },
        { name: "dpcBridge", type: "address" },
        { name: "vault", type: "address" },
      ],
    } as const;
    const withdrawalMessage = {
      withdrawalId: 0n,
      amount,
      recipient: baseRecipient,
      dpcChainId: 27272n,
      dpcBridge: wrapped.address,
      vault: vault.address,
    };
    const withdrawalSignatures = await Promise.all(operators.slice(0, 3).map((operator) => operator.signTypedData({
      account: operator.account,
      domain: { name: "DPC Base USDC Vault", version: "1", chainId: localChainId, verifyingContract: vault.address },
      types: withdrawalType,
      primaryType: "Withdrawal",
      message: withdrawalMessage,
    })));
    await vault.write.releaseWithdrawal([0n, amount, baseRecipient, withdrawalSignatures]);
    assert.equal(await usdc.read.balanceOf([baseRecipient]), amount);
    assert.equal(await usdc.read.balanceOf([vault.address]), 0n);
    await assert.rejects(vault.write.releaseWithdrawal([0n, amount, baseRecipient, withdrawalSignatures]), /ALREADY_RELEASED/);
  });
});
