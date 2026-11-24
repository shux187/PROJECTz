// Writes testdata/openzeppelin.json: trees, leaf hashes and proofs from OpenZeppelin's own
// @openzeppelin/merkle-tree library, for the Rust tests to compare with.
//
//   cd scripts/oz-vectors && npm ci && node generate.mjs > ../../testdata/openzeppelin.json
//
// Every proof is checked with the library's own verifier before it's written.

import { StandardMerkleTree } from "@openzeppelin/merkle-tree";
import { createRequire } from "node:module";

const { version } = createRequire(import.meta.url)("@openzeppelin/merkle-tree/package.json");

const word = (i) => "0x" + i.toString(16).padStart(64, "0");
const address = (i) => "0x" + (i * 0x1111).toString(16).padStart(40, "0");

const cases = [
  {
    // The shape of a token airdrop: who gets how much. Mixed-case addresses carry EIP-55
    // checksums; lowercase ones carry none.
    name: "airdrop",
    types: ["address", "uint256"],
    values: [
      ["0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed", "5000000000000000000"],
      ["0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359", "2500000000000000000"],
      ["0xdbF03B407c01E7cD3CBea99509d93f8DDDC8C6FB", "0"],
      ["0xD1220A0cf47c7B9Be7A2E6BA89F429762e7b9aDb", "1"],
      ["0x1111111111111111111111111111111111111111", "123456789"],
      ["0x2222222222222222222222222222222222222222",
        "115792089237316195423570985008687907853269984665640564039457584007913129639935"],
      ["0x0000000000000000000000000000000000000000", "42"],
    ],
  },
  {
    name: "flags",
    types: ["bool", "bytes32"],
    values: [
      [true, word(1)],
      [false, word(2)],
      [true, "0x" + "ff".repeat(32)],
      [false, word(0)],
    ],
  },
  { name: "single", types: ["uint256"], values: [["7"]] },
  {
    // Two equal leaves: the library keeps both, in the order given.
    name: "duplicates",
    types: ["address"],
    values: [[address(3)], [address(1)], [address(3)]],
  },
  {
    name: "mixed",
    types: ["address", "uint256", "bytes32", "bool"],
    values: Array.from({ length: 13 }, (_, i) => [address(i + 1), String(i * 1000), word(i * 7), i % 2 === 0]),
  },
];

const out = {
  source: `@openzeppelin/merkle-tree ${version}`,
  cases: cases.map(({ name, types, values }) => {
    const tree = StandardMerkleTree.of(values, types);
    const dumped = tree.dump();
    return {
      name,
      types,
      root: tree.root,
      leaves: values.map((value, i) => {
        const proof = tree.getProof(i);
        if (!StandardMerkleTree.verify(tree.root, types, value, proof)) {
          throw new Error(`${name}: the proof for leaf ${i} doesn't verify`);
        }
        return {
          value: value.map(String),
          hash: tree.leafHash(value),
          tree_index: dumped.values[i].treeIndex,
          proof,
        };
      }),
    };
  }),
};

process.stdout.write(JSON.stringify(out, null, 1) + "\n");
