# DPC Chain

**DPC Chain** is an EVM-compatible blockchain built on Hyperledger Besu with QBFT consensus. **DPC (Digital Public Coin)** is its native coin.

Website: https://dpc-chain.com · Testnet: https://dpc-chain.com/testnet · Explorer: https://dpc-chain.com/explorer · Telegram: https://t.me/DPCChain

> **Status:** The public **testnet is live**. The mainnet is in preparation – there is no public mainnet RPC yet. The contracts in this repository have **not been audited** yet.

## Networks

| | Testnet | Mainnet |
|---|---|---|
| Name | DPC Chain Testnet | DPC Chain |
| Chain ID | **27270** (`0x6a86`) | **27272** (`0x6a88`) |
| RPC | `https://testnet-rpc.dpc-chain.com` | not yet public |
| Currency | DPC (18 decimals) | DPC (18 decimals) |
| Explorer | https://dpc-chain.com/explorer | – |
| Status | live | planned |
| Client / consensus | Hyperledger Besu · QBFT · ~5 s blocks | Hyperledger Besu · QBFT |

Machine-readable: [`networks/testnet.json`](networks/testnet.json), [`networks/mainnet.json`](networks/mainnet.json).

## Try the testnet

1. Open https://dpc-chain.com/testnet and click **Add to MetaMask** (or add the network manually with the values above).
2. Get free test coins from the **faucet** (1,000 test DPC + 100 tUSDC per address per day).
3. Swap test DPC ⇄ tUSDC directly on the testnet page and follow every transaction in the [DPC Explorer](https://dpc-chain.com/explorer).
4. In Telegram you can also use `/testnet` and `/faucet 0x…` in the DPC Chain chat.

Test coins have **no value** and cannot be exchanged for real money. The testnet may be reset at any time. Details: [`docs/testnet.md`](docs/testnet.md)

## Contracts

Solidity 0.8.28, OpenZeppelin 5, built with Hardhat 3 (optimizer 200 runs, `viaIR`).

| Area | Contracts |
|---|---|
| DEX (Uniswap-V2-style AMM) | [`WDPC`](contracts/WDPC.sol), [`DPCDexFactory`](contracts/DPCDexFactory.sol), [`DPCPair`](contracts/DPCPair.sol), [`DPCRouter`](contracts/DPCRouter.sol) |
| Presale | [`DPCPresaleStaking`](contracts/DPCPresaleStaking.sol), [`DPCPresaleDistributor`](contracts/presale/DPCPresaleDistributor.sol) |
| Governance | [`DPCMultisig`](contracts/governance/DPCMultisig.sol), [`DPCSupplyLock`](contracts/governance/DPCSupplyLock.sol), [`DPCVesting`](contracts/governance/DPCVesting.sol) |
| USDC bridge (planned) | [`BaseUSDCVault`](contracts/bridge/BaseUSDCVault.sol), [`DPCWrappedUSDC`](contracts/bridge/DPCWrappedUSDC.sol) |
| Utilities / test | [`Multicall3`](contracts/utils/Multicall3.sol), [`TestUSDC`](contracts/test/TestUSDC.sol), [`TestToken`](contracts/TestToken.sol) |

### Build and test

```bash
npm install
npx hardhat compile
npx hardhat test
```

## Testnet deployment (chain ID 27270)

| Contract | Address |
|---|---|
| WDPC | `0x3C9d3ce8530FCe6f31f38Cd3f0acfB77F80C1D07` |
| DPCDexFactory | `0x265066da3c4aDB7AC8D6C0D9025Fe8344b77F0F2` |
| DPCRouter | `0xC188135F7c105095a1c0Ad3BCbd9899D9aa43040` |
| DPCPair (WDPC/tUSDC) | `0x453D99e3887639F1Ede7cE9D2FEC1787206d999e` |
| TestUSDC | `0x23669dd0b7184eEF906E81bF63A4857977482f01` |
| Multicall3 | `0x0ECF32a7FA848BeA9988f9210131D42b8651851B` |

ABIs: [`deployments/testnet/abi`](deployments/testnet/abi).

The deployed bytecode of all testnet contracts (including the pair code inside the factory) matches the source code in this repository when compiled with Solidity 0.8.28, optimizer 200 runs, `viaIR`, EVM version `cancun` – only the metadata hash differs.

## Security

Please report vulnerabilities privately – see [`SECURITY.md`](SECURITY.md). Do not open public issues for security problems.

## Disclaimer

This repository is for information and development purposes. Nothing here is financial advice or an offer to buy or sell anything. Crypto assets are risky; you can lose your entire investment.

## License

MIT – see [`LICENSE`](LICENSE).
