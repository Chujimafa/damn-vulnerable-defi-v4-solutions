# Damn Vulnerable DeFi Challenges 2 Naive receiver Walkthrough:

**Related Concepts: EIP712, Delegatecall, Signature, FlashLoan, Calldata, Meta-transaction**

This challenge is described as easy, but I actually think it is very difficult. It combines flash loans, delegatecall, and signature verification. You need to understand EIP-712, including how to create the structHash and the final digest. You also need to understand how to manually construct the calldata and how to modify or forge it. In addition, you must understand what a meta-transaction is — a mechanism where a contract is not called directly by the user, but through a third party.

The goal is to transfer 1000 WETH from the NaiveReceiverPool contract and 10 ETH from the FlashLoanReceiver contract to the recovery address.

## Contracts & Roles

**Multicall**: Uses `delegatecall`, allowing multiple function calls to be executed within a single transaction.


**NaiveReceiverPool**: Inherits from `Multicall`. It allows users to deposit and withdraw funds and also provides flash loans. The flash loan fee is 1 WETH per loan. Initially, it holds 1000 WETH deposited by the deployer. It allows any user to interact with it through the `rustedForwarder` contract.

**BasicForwarder**: Allows anyone to submit a signed request and execute it through the forwarder, enabling calls to `NaiveReceiverPool` on behalf of the original signer (meta-transaction).

**FlashLoanReceiver**: A flash loan borrower contract. Whenever it receives a flash loan from the pool, it automatically repays the principal plus the fixed 1 WETH fee.


## Who is `msg.sender`
Here is the core of the exploit: who is the real `msg.sender`?

In `NaiveReceiverPool`, when a call is made through the trustedForwarder, the contract does not use msg.sender directly. Instead, it reads the `last 20 bytes` of msg.data and treats that value as the actual sender. Since funds can only be taken out through withdraw, the attack must exploit this mechanism to forge the sender address.

``` solidity
  function _msgSender() internal view override returns (address) {
        if (msg.sender == trustedForwarder && msg.data.length >= 20) {
            return address(bytes20(msg.data[msg.data.length - 20:]));
        } else {
            return super._msgSender();
        }
    }
```
In this scenario, the deployer initially deposited 1000 WETH and is also the feeReceiver. Therefore, if the deployer calls withdraw, all the funds can be drained.This means the forged msg.sender must be the deployer.

Additionally, NaiveReceiverPool uses `delegatecall` in multicall to execute multiple function calls while preserving the `original msg.sender` and execution context. If it used call instead, msg.sender would become the contract itself, breaking the meta-transaction logic. Because delegatecall keeps msg.sender unchanged, the forwarder remains the caller, which allows _msgSender() to read the appended address from calldata.

```solidity
Address.functionDelegateCall(address(this), data[i]);
```
Because delegatecall preserves msg.sender and execution context, we can manipulate the calldata to append a forged address at the end. By carefully crafting the calldata, we can make the contract believe that the deployer is the sender and successfully withdraw all the funds.

## Process
The attack consists of two main steps:
1. Execute 10 flash loans to drain 10 WETH from FlashLoanReceiver into NaiveReceiverPool (each loan costs a 1 WETH fee).
2. Forge msg.sender as the deployer in order to withdraw all the funds from the pool.
   
### The overall flow is:

```
Player signs the meta-transaction
        ↓
BasicForwarder.execute()
        ↓
NaiveReceiverPool.multicall()
        ↓
(inside multicall via delegatecall)
        ↓
10 × NaiveReceiverPool.flashLoan()
        ↓
NaiveReceiverPool.withdraw()  + append deployer address to calldata
        ↓
_msgSender() reads the last 20 bytes of calldata
```

### Step-by-step Explanation:

1. **The player signs a meta-transaction**
   The player must sign a valid request, and the request.from field must be set to the player’s address because BasicForwarder.execute() verifies the request before executing it. To generate a valid signature, you first compute the structHash, then derive the EIP-712 digest from that structHash, sign the digest to obtain the (v, r, s) values, and finally pack (v, r, s) together to form the complete signature

2. **Execute the request via BasicForwarder**
   The signed request is submitted to BasicForwarder.execute(). Inside multicall, delegatecall is used to execute multiple function calls in the context of NaiveReceiverPool. In total, 11 calls are executed. 

3. **Drain 10 WETH using flash loans**
   The first 10 calls trigger `flashLoan()`, and since each flash loan charges a fixed 1 WETH fee, the FlashLoanReceiver automatically repays the loan plus the fee every time. As a result, 1 WETH is transferred to NaiveReceiverPool per loan, and after 10 flash loans, all 10 WETH from FlashLoanReceiver have been drained into the pool.

4. **Forge msg.sender and withdraw all funds**
   The final call is a manipulated `withdraw()` call where we append the deployer’s address to the end of the calldata. Since the call goes through BasicForwarder, the pool’s `_msgSender()` function reads the last 20 bytes of `msg.data` as the real sender. By placing the deployer’s address there, we successfully forge msg.sender, and with the help of delegatecall, we can bypass the restrictions and withdraw all the funds from the pool.

The key challenges are generating the correct signature, constructing the calldata precisely, and understanding the behavior of delegatecall. Combining all these concepts makes this challenge actually very hard. Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/naive-receiver/NaiveReceiver.t.sol)