/**
 * Minimal Merkle tree compatible with OpenZeppelin's MerkleProof (sorted-pair keccak256) and the
 * double-hashed leaf format used by DPCPresaleDistributor:
 *   leaf = keccak256(bytes.concat(keccak256(abi.encode(address account, uint256 cumulativeAmount))))
 */
import { concat, encodeAbiParameters, getAddress, keccak256, type Address, type Hex } from "viem";

export type Entry = { account: Address; amount: bigint };

export const leafHash = (account: Address, amount: bigint): Hex =>
  keccak256(concat([keccak256(encodeAbiParameters([{ type: "address" }, { type: "uint256" }], [account, amount]))]));

const hashPair = (a: Hex, b: Hex): Hex => (BigInt(a) < BigInt(b) ? keccak256(concat([a, b])) : keccak256(concat([b, a])));

export function buildTree(entries: Entry[]) {
  if (entries.length === 0) throw new Error("No entries.");
  const seen = new Set<string>();
  const normalized = entries.map((e) => {
    const account = getAddress(e.account);
    if (seen.has(account)) throw new Error(`Duplicate account ${account}; merge amounts first.`);
    seen.add(account);
    if (e.amount <= 0n) throw new Error(`Non-positive amount for ${account}`);
    return { account, amount: e.amount, leaf: leafHash(account, e.amount) };
  });
  const layers: Hex[][] = [normalized.map((e) => e.leaf)];
  while (layers[layers.length - 1].length > 1) {
    const prev = layers[layers.length - 1];
    const next: Hex[] = [];
    for (let i = 0; i < prev.length; i += 2) next.push(i + 1 < prev.length ? hashPair(prev[i], prev[i + 1]) : prev[i]);
    layers.push(next);
  }
  const root = layers[layers.length - 1][0];
  const proofFor = (index: number): Hex[] => {
    const proof: Hex[] = [];
    for (let level = 0; level < layers.length - 1; level++) {
      const layer = layers[level];
      const sibling = index ^ 1;
      if (sibling < layer.length) proof.push(layer[sibling]);
      index = Math.floor(index / 2);
    }
    return proof;
  };
  const claims = normalized.map((e, i) => ({ account: e.account, amount: e.amount, proof: proofFor(i) }));
  const total = normalized.reduce((a, e) => a + e.amount, 0n);
  return { root, claims, total };
}

export function verify(root: Hex, account: Address, amount: bigint, proof: Hex[]) {
  let hash = leafHash(account, amount);
  for (const p of proof) hash = hashPair(hash, p);
  return hash === root;
}
