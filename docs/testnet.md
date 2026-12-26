# DPC Chain Testnet

| Parameter | Value |
|---|---|
| Network name | DPC Chain Testnet |
| RPC URL | https://testnet-rpc.dpc-chain.com |
| Chain ID | 27270 (hex `0x6a86`) |
| Currency symbol | DPC |
| Decimals | 18 |
| Block time | ~5 seconds |
| Consensus | QBFT (Hyperledger Besu) |

## Add the network to MetaMask

The easiest way is the **Add to MetaMask** button on https://dpc-chain.com/testnet.
Manually: MetaMask → *Networks* → *Add a network* → *Add a network manually*, then enter the values above.

To see test USDC in MetaMask, use **Show tUSDC in wallet** on the testnet page, or import the token
`0x23669dd0b7184eEF906E81bF63A4857977482f01` (symbol `tUSDC`, 6 decimals).

## Faucet

Once per day and address you receive **1,000 test DPC** (for gas and swaps) and **100 tUSDC**.

- Web: https://dpc-chain.com/testnet
- Telegram: `/faucet 0xYourAddress` in the DPC Chain chat

## Public status API

`GET https://testnet-rpc.dpc-chain.com/api/status` returns block height, block time, faucet statistics, DEX pool reserves and contract addresses as JSON.

## Test trading activity

An automated test trader (SOLBOT test mode) makes a small swap about every 10 minutes to show that the DEX and liquidity work. These are test trades with test coins only.

## Notes

- Test coins have no value.
- The testnet may be reset; addresses and balances can change after a reset.
- The testnet is separate from the presale and from the future mainnet (chain ID 27272).
