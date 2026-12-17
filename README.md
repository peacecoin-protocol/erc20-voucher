## Foundry

**Foundry is a blazing fast, portable and modular toolkit for Ethereum application development written in Rust.**

Foundry consists of:

-   **Forge**: Ethereum testing framework (like Truffle, Hardhat and DappTools).
-   **Cast**: Swiss army knife for interacting with EVM smart contracts, sending transactions and getting chain data.
-   **Anvil**: Local Ethereum node, akin to Ganache, Hardhat Network.
-   **Chisel**: Fast, utilitarian, and verbose solidity REPL.

## Documentation

https://book.getfoundry.sh/

## Usage

### Voucher claims

Merkle leaves use a double hash to keep 64-byte values from being interpreted as
internal tree nodes:

```solidity
keccak256(bytes.concat(keccak256(abi.encode(code))))
```

A claim uses a two-transaction commit-reveal flow. First call `commitClaim`
with `getClaimCommitment(issuanceId, code, claimant, salt)`. Call `claim` with
the same salt in a later block. The salt must be generated randomly and kept
private until the claim transaction.

After an issuance ends, its owner can recover unclaimed funds with
`withdrawRemainingReserve`.

When upgrading a proxy that predates reserve accounting, call `initializeV2`
through `upgradeToAndCall`. The supplied reserves must be reconciled with the
proxy's actual token balances. New deployments must call only `initialize`.

### Build

```shell
$ forge build
```

### Test

```shell
$ forge test
```

### Format

```shell
$ forge fmt
```

### Gas Snapshots

```shell
$ forge snapshot
```

### Anvil

```shell
$ anvil
```

### Deploy

```shell
$ forge script script/Counter.s.sol:CounterScript --rpc-url <your_rpc_url> --private-key <your_private_key>
```

### Cast

```shell
$ cast <subcommand>
```

### Help

```shell
$ forge --help
$ anvil --help
$ cast --help
```
