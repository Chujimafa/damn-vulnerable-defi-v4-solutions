# Damn Vulnerable DeFi V4 Walkthrough: Challenges 1-18 Breakdown 
	
## 1 Unstoppable

**Related Concepts:** `ERC4626` · `ERC20`

> The goal of the Unstoppable challenge is to make the vault stop offering flash loans.

To achieve this, we need to trigger a failure in the vault’s `flashLoan()` function. If the flash loan fails, the `UnstoppableMonitor` catches the error and pauses the vault by calling `setPause(true)`. Once paused, the vault will stop offering flash loans, which behaves as follows:

```javascript
try vault.flashLoan(this, asset, amount, bytes("")) {
    emit FlashLoanStatus(true);
} catch {
    // Something bad happened
    emit FlashLoanStatus(false);
    // Pause the vault
    vault.setPause(true);
```

Inside the vault’s `flashLoan()` function, the following invariant check is enforced:

```javascript
uint256 balanceBefore = totalAssets();
if (convertToShares(totalSupply) != balanceBefore) revert InvalidBalance();
```

In the vault, the underlying asset is the DVT token, so `totalAssets` is the balance of DVT tokens held in the vault.
The vault inherits from ERC4626, which itself is an ERC20 and has its own share token.
`totalSupply` is the total amount of share tokens that have been minted.

```
totalAssets() =  the vault’s underlying token balance (DVT)
totalSupply   =  the total amount of vault shares
```

In this case, they are the same because there is no decrease or increase in share tokens.
To trigger the error, we have to send some DVT tokens to the vault, making `totalAssets` greater than `totalSupply`.

---

Here is the [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/unstoppable/Unstoppable.t.sol).



## 2 Naive receiver

**Related Concepts:** `EIP712` · `Delegatecall` · `Signature` · `FlashLoan` · `Calldata` · `Meta-transaction`

> I’ve created a separate walkthrough for this section. You can check it [here](/WalkThrough/Naive_receiver_Walkthrough.md).

## 3 Truster

**Related Concepts:** `functionCall` · `approve`

> Our goal is to transfer all the funds from TrusterLenderPool to the recovery address. Since the attack can only be executed once, we need to write an attack contract to complete everything in a single transaction.

In the `flashLoan` function of `TrusterLenderPool`, there is a line of code that can be abused:

```solidity
target.functionCall(data);
```

This line makes an external call to any target contract using the provided calldata. During this call, `msg.sender` is still `TrusterLenderPool`.

Because the target address can be any contract, we can set it to the `ERC20 token contract` and craft the calldata to call `approve` function, giving our attack contract an allowance from TrusterLenderPool. Since the pool is the caller, the token contract will think the pool is approving the allowance.

After that, we can call `transferFrom` function to move all the tokens from TrusterLenderPool to the recovery address and drain the funds in one transaction.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/truster/Truster.t.sol)


## 4 Side Entrance

**Related Concepts:** `flash loan`

> When the `flashLoan` function of `SideEntranceLenderPool` is called, it sends ETH to `msg.sender` by calling its `execute()` function. After `execute()` returns, the pool checks whether its current balance is at least `balanceBefore`. If the balance is restored, the flash loan is considered repaid.

```javascript
function flashLoan(uint256 amount) external {
    uint256 balanceBefore = address(this).balance;

    IFlashLoanEtherReceiver(msg.sender).execute{value: amount}();

    if (address(this).balance < balanceBefore) {
        revert RepayFailed();
    }
}
```

The vulnerability arises because the pool also allows users to `deposit()` and `withdraw()`.
The flash loan mechanism does not require repayment via `transferFrom` or enforce that the funds come directly from the borrower’s balance.
During the `execute()` call, the attacker can simply deposit the borrowed ETH back into the pool using `deposit()`. This restores the pool’s balance to `balanceBefore`, so the flash loan check passes. However, the deposit is credited to the attacker’s internal balance. After the flash loan finishes, the attacker can call `withdraw()` to drain the pool.

To exploit this, the attacker contract must implement:
- `execute()` — to deposit the borrowed ETH back into the pool
- `receive()` — to receive ETH when calling `withdraw()`

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/side-entrance/SideEntrance.t.sol)

## 5 The Rewarder

**Related Concepts:** `bitmap` · `Merkle tree` · `reentrancy`

> This challenge involves several concepts such as bitmap, Merkle tree, and reentrancy, which can make it confusing at first. However, the core idea is simply to exploit the vulnerability to drain all the tokens from the contract.

A bitmap is a gas-efficient alternative to using a standard boolean mapping. Normally, a structure like `mapping(uint256 => bool)` consumes one storage slot for each boolean value. In contrast, a bitmap packs 256 boolean flags into a single storage slot, since each storage slot in the EVM is 256 bits. `wordPosition` determines which `uint256` storage slot contains the value, while `bitPosition` specifies the exact bit inside that slot that represents the flag.

The `claimRewards` function updates the claimed state for `msg.sender` only in two situations: when the token changes for the first time and when the loop reaches the last element of the `inputClaims` array. For the claims in the middle of the array, the contract does not check whether the claim has already been executed, and it proceeds to transfer the tokens directly.

During each iteration, the function verifies whether the claim proof is valid using the Merkle tree. If the proof is valid, the specified amount of tokens is transferred to `msg.sender` in each iteration.

```solidity
function claimRewards(Claim[] memory inputClaims, IERC20[] memory inputTokens) external {
    ...
        if (token != inputTokens[inputClaim.tokenIndex]) {
            // it is for first time, first time will be 0
            if (address(token) != address(0)) {
                if (!_setClaimed(token, amount, wordPosition, bitsSet)) revert AlreadyClaimed();
            }
    ...
        // for the last claim
        if (i == inputClaims.length - 1) {
            if (!_setClaimed(token, amount, wordPosition, bitsSet)) revert AlreadyClaimed();
        }
    ...
        bytes32 leaf = keccak256(abi.encodePacked(msg.sender, inputClaim.amount));
        bytes32 root = distributions[token].roots[inputClaim.batchNumber];

        if (!MerkleProof.verify(inputClaim.proof, root, leaf)) revert InvalidProof();

        inputTokens[inputClaim.tokenIndex].transfer(msg.sender, inputClaim.amount);
    }
}
```

We can then construct a malicious `inputClaims` array to exploit this vulnerability:

### Attack Steps

1. **Get Valid Proofs** — Each claim's proof must be valid, so we have to get the valid proof. Use `getProof` from `MurkyBase` to get the proof; it needs the data and the index. To calculate the proof, we need a helper function to get the index of the player's data and the amount, using the following function:

```solidity
function _findAMountUndIndex(string memory path, address user) private view returns(uint256 amount, uint256 index){
    Reward[] memory rewards =
    abi.decode(vm.parseJson(vm.readFile(string.concat(vm.projectRoot(), path))), (Reward[]));
    for (uint256 i = 0; i < rewards.length; i++) {
        if(rewards[i].beneficiary == user){
            return (rewards[i].amount, i);
        }
    }
}
```

2. **Construct Malicious `inputClaims`** — We construct a malicious `inputClaims` array to drain the Distributor. The number of attack iterations is determined by:

```solidity
uint256 dvtAttackNumber = TOTAL_DVT_DISTRIBUTION_AMOUNT / dvtAmount;
uint256 wethAttackNumber = TOTAL_WETH_DISTRIBUTION_AMOUNT / wethAmount;
```

We set the array length to `dvtAttackNumber + wethAttackNumber`. Since each claim for a specific token is identical and repeated, we can successfully drain the Distributor.

```solidity
for (uint256 i=0; i<dvtAttackNumber + wethAttackNumber; i++){
    if (i < dvtAttackNumber) {
        claimsPlayer[i] = claimdvt;
    } else {
        claimsPlayer[i] = claimweth;
    }
}
```

The exploit lies in the fact that the `claimed` status is only set after the entire batch is processed, rather than updating it for each individual claim. The contract only performs the check at the beginning and for the last index of each token.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/the-rewarder/TheRewarder.t.sol)

## 6 Selfie

**Related Concepts:** `Governance` · `ERC-3156` · `delegate`

> The SelfiePool has a function called `emergencyExit` that transfers all the tokens to a receiver, but it can only be called by Governance. So, to take all the money from the pool to the receiver account, we need to have enough votes to queue an action and then execute it.

```solidity
function emergencyExit(address receiver) external onlyGovernance {
    uint256 amount = token.balanceOf(address(this));
    token.transfer(receiver, amount);

    emit EmergencyExit(receiver, amount);
}
```

```solidity
function _hasEnoughVotes(address who) private view returns (bool) {
    uint256 balance = _votingToken.getVotes(who);
    uint256 halfTotalSupply = _votingToken.totalSupply() / 2;
    return balance > halfTotalSupply;
}
```

We need an attack contract that inherits from `IERC3156FlashBorrower`. The attack steps are as follows:

### Attack Steps

1. **Flash Loan + Delegate** — Get a flash loan of all `DamnValuableVotes` tokens and delegate the voting power to the attack contract (the `delegate` function is inherited from `Votes.sol`).
2. **Build Calldata** — Create the calldata to call the `emergencyExit` function, which transfers all tokens to the receiver.
3. **Queue Action** — Queue the action in the governance contract.
4. **Execute** — Execute the action after the delay.

The problem here is that once a malicious action has its `proposedAt` timestamp set and the required time has passed, it will be executed because it cannot be revoked. Anyone can use a flash loan to send themselves all the tokens, giving them enough votes to create and queue any action.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/selfie/Selfie.t.sol)


## 7 Compromised

**Related Concepts:** `Base64` · `Hex` · `Private Key Disclosure` · `Oracle Manipulation` · `Median Price`

> The Web2 HTTP response leaks **Hex and Base64 encoded private keys** — a classic **Sensitive Information Disclosure**. By decoding them, we recover the private keys of two trusted price reporters and can derive their addresses using `cast wallet address`.

### Attack Steps

1. **Manipulate the Price (Set Low)** — We use `postPrice()` from the `TrustfulOracle` contract. By signing transactions with the two compromised reporter keys, we set the NFT price to **0.01 ETH**.

```solidity
function postPrice(string calldata symbol, uint256 newPrice) external onlyRole(TRUSTED_SOURCE_ROLE) {
    _setPrice(msg.sender, symbol, newPrice);
}
```

2. **Exploit the Median Price and Buy the NFT** — We call `buyOne()` on the `Exchange` contract. The exchange fetches the NFT price via `getMedianPrice()`, which sorts all reported prices and picks the middle value. Since there are only **3 trusted reporters** and we control **2 of them**, the median becomes **0.01 ETH**, letting us buy the NFT for almost nothing.

```solidity
LibSort.insertionSort(prices);
if (prices.length % 2 == 0) {
    uint256 leftPrice = prices[(prices.length / 2) - 1];
    uint256 rightPrice = prices[prices.length / 2];
    return (leftPrice + rightPrice) / 2;
} else {
    return prices[prices.length / 2];
}
```

3. **Set the Price High and Sell the NFT** — After buying the NFT, we use the same compromised keys to set the price equal to the **entire ETH balance of the `Exchange` contract**. Then we call `sellOne()` to sell the NFT back and **drain all funds** from the exchange.

This is a **Private Key Disclosure → Oracle Manipulation** attack chain. The root cause is leaking signing keys, which allows full control over the median price oracle.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/compromised/Compromised.t.sol)


## 8 Puppet

**Related Concepts:** `Oracle Manipulation` · `AMM` · `Uniswap V1` · `Collateralized Lending`

> To pass this challenge, we must borrow all DVT tokens from the Lending Pool. However, the pool requires users to deposit double the borrow amount in ETH as collateral. To exploit this, we need to make the price of DVT (in ETH) as low as possible.
> The Lending Pool uses a Uniswap V1 Exchange as its price oracle. This exchange currently has very low liquidity (10 ETH and 10 DVT), making it extremely easy to manipulate.

Uniswap V1 uses an **AMM (Automated Market Maker)** to calculate token prices. The product of the DVT amount and the ETH amount in the pool must always remain constant:

```
ETH_reserve * DVT_reserve = k
```

So the DVT price is:

```
price(DVT) = ETH_reserve / DVT_reserve
```

```solidity
function _computeOraclePrice() private view returns (uint256) {
    // calculates the price of the token in wei according to Uniswap pair
    return uniswapPair.balance * (10 ** 18) / token.balanceOf(uniswapPair);
}
```

To make the price of DVT lower, we need to make the pool have less ETH and more DVT.

### Attack Steps

1. **Dump DVT into the Pool** — We use the `tokenToEthSwapInput` function to swap our initial 1,000 DVT for ETH in the Uniswap pool. This big swap floods the pool with DVT and drains most of its ETH. As a result, the `ETH / DVT` ratio drops a lot, crashing the DVT price.

2. **Borrow All DVT** — Now that the oracle reports a very small price for DVT, the required ETH collateral becomes very small. We can now borrow all the DVT from the Lending Pool using a small amount of ETH.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/puppet/Puppet.t.sol)


## 9 Puppet V2

**Related Concepts:** `Oracle Manipulation` · `AMM` · `Uniswap V2` · `Spot Price Oracle`

> Similar to the Puppet challenge, our goal is to crash the DVT price so we can borrow all DVT tokens from the pool using as little WETH as possible. The primary difference is that `PuppetV2Pool` doesn't manually calculate the price ratio. Instead, it determines the required WETH collateral by calling the `_getOracleQuote` function, which relies on the official Uniswap V2 Library's `quote` function as its oracle.

The `quote` function calculates the equivalent amount of one asset based on the current reserves of the pool:

```solidity
function _getOracleQuote(uint256 amount) private view returns (uint256) {
    (uint256 reservesWETH, uint256 reservesToken) =
        UniswapV2Library.getReserves({factory: _uniswapFactory, tokenA: address(_weth), tokenB: address(_token)});

    return UniswapV2Library.quote({amountA: amount * 10 ** 18, reserveA: reservesToken, reserveB: reservesWETH});
}
```

```solidity
// given some amount of an asset and pair reserves, returns an equivalent amount of the other asset
function quote(uint256 amountA, uint256 reserveA, uint256 reserveB) internal pure returns (uint256 amountB) {
    require(amountA > 0, "UniswapV2Library: INSUFFICIENT_AMOUNT");
    require(reserveA > 0 && reserveB > 0, "UniswapV2Library: INSUFFICIENT_LIQUIDITY");
    amountB = amountA * reserveB / reserveA;
}
```

By using the spot reserves (**`reserveB / reserveA`**) to calculate collateral requirements, the protocol becomes highly vulnerable to price manipulation. An attacker can shift this ratio in a single transaction to make one asset appear much "cheaper" than it actually is. The attack follows the same logic as Puppet: by swapping all our DVT tokens into the Uniswap V2 pool, we increase the DVT reserve and drain the WETH, crashing the price so that we can borrow all the DVT with a very small WETH deposit.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/puppet-v2/PuppetV2.t.sol)

## 10 Free Rider

**Related Concepts:** `IERC721Receiver` · `Flash Loan` · `Logic Error` · `CEI`

> The marketplace offers 6 NFTs at 15 ETH each, requiring a total of 90 ETH to purchase the collection and claim the bounty from the `RecoveryManager`.

The vulnerability exists in the `_buyOne` function, which transfers the NFT to the buyer before settling the payment. Because the ownership is transferred first, the buyer becomes the new `ownerOf` the NFT. Consequently, when the contract attempts to pay the "seller," it reads `ownerOf` again — which now returns the buyer — and inadvertently sends the ETH back to the buyer, allowing anyone to acquire the NFTs for free.

```solidity
// transfer from seller to buyer
DamnValuableNFT _token = token; // cache for gas savings
_token.safeTransferFrom(_token.ownerOf(tokenId), msg.sender, tokenId);

// pay seller using cached token
payable(_token.ownerOf(tokenId)).sendValue(priceToPay);
```

### Attack Steps

1. **Flash Loan Initiation** — With an initial balance of 0.1 ETH, initiate a flash loan from the `UniswapV2Pool` to borrow 15 ETH. (Note: 0.1 ETH is just enough to cover the 0.3% flash loan fee for a 15 ETH loan.)
2. **Marketplace Exploitation** — Call `buyMany` to purchase all 6 NFTs. Because the 15 ETH is refunded to the buyer after each internal transaction, you only need enough capital for one NFT (15 ETH) to loop through and acquire the entire collection.
3. **Bounty Redemption** — Transfer the 6 acquired NFTs to the `RecoveryManager` contract to trigger and receive the bounty payment.
4. **Flash Loan Repayment** — Use the received bounty to pay back the 15 ETH loan plus the fee to the Uniswap pool.

This is a logic error caused by not following the **CEI (Checks-Effects-Interactions)** pattern. The contract changes the ownership state before sending the payment, which causes it to pay the wrong address.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/free-rider/FreeRider.t.sol)


## 11 Backdoor

**Related Concepts:** `Safe{Wallet}` · `SafeProxy` · `Singleton` · `proxy` · `delegatecall` · `IProxyCreationCallback` · `crafted calldata`

> `SafeProxy` is a proxy contract which holds the address and the assets; it is logic-less and only stores the state. It has a `fallback()` function — when the contract is called, it triggers a `delegatecall` to the Singleton. The Singleton is the implementation which stores all the business logic, such as `Safe.sol`.

`WalletRegistry` inherits from `IProxyCreationCallback` and must implement the `proxyCreated` function. This function is triggered by the `SafeProxyFactory` and expects an initializer (calldata). We provide crafted calldata to the `setup` function so it can execute custom logic during the initialization phase.

```solidity
if (bytes4(initializer[:4]) != Safe.setup.selector) {
    revert InvalidInitialization();
}
```

In the `setup` function, there is an optional parameter that allows the wallet to execute a `delegatecall` to an external contract during its creation.

**Delegatecall execution flow:**

1. `SafeProxy` (via `WalletRegistry::proxyCreated`) → `Singleton::setup`
2. `Singleton::setup` → `setupModules` → `delegatecall(to, data)`

```solidity
* @param to Contract address for optional delegate call.
* @param data Data payload for optional delegate call.

function setup(
    address[] calldata _owners,
    uint256 _threshold,
    address to,
    bytes calldata data,
    address fallbackHandler,
    address paymentToken,
    uint256 payment,
    address payable paymentReceiver
) external {
```

We can craft a malicious `to` address and `data` payload. The `to` will be our attack contract, and the `data` will call `approve` to grant permission to that contract. After that, we use `transferFrom` to withdraw all tokens from the new `SafeProxy` wallet.

**Interaction Flow:**

`WalletRegistry` → `SafeProxyFactory` → `SafeProxy::fallback()` → `delegatecall` → `Singleton::setup()` → `setupModules()` → `delegatecall` → `AttackerContract`

The exploit uses a **nested `delegatecall`** to pre-approve DVT tokens to an attack contract during wallet initialization.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/backdoor/Backdoor.t.sol)


## 12 Climber

**Related Concepts:** `UUPSUpgradeable` · `ERC1967Proxy` · `Checks-Effects-Interactions` · `functionCall`

> The relationship between the proxy and implementation can be confusing. The vault is an `ERC1967Proxy` contract that stores all the funds and state (storage). The implementation (the logic) is `ClimberVault`. Casting the address as `ClimberVault(...)` allows the proxy to execute functions from the implementation. Additionally, `initialize()` was called to transfer ownership to the `ClimberTimelock`.

**The roles:**

- **vault** — The proxy contract that holds all funds and storage.
- **ClimberVault** — The implementation contract that is upgradeable; it contains only the logic and has no storage.
- **ClimberTimelock** — The owner of the vault. Although the owner is set via `ClimberVault` logic, since the proxy holds all state and the implementation holds none, the proxy’s owner remains the same even when the implementation is changed.

```solidity
vault = ClimberVault(
    address(
        new ERC1967Proxy(
            address(new ClimberVault()), // implementation
            abi.encodeCall(ClimberVault.initialize, (deployer, proposer, sweeper)) // initialization data
        )
    )
);
```

```solidity
function initialize(address admin, address proposer, address sweeper) external initializer {
    // Initialize inheritance chain
    __Ownable_init(msg.sender);
    __UUPSUpgradeable_init();

    // Deploy timelock and transfer ownership to it
    transferOwnership(address(new ClimberTimelock(admin, proposer)));

    _setSweeper(sweeper);
    _updateLastWithdrawalTimestamp(block.timestamp);
}
```

`ClimberTimelock` has the privileged right to perform any action. However, the external `execute()` function, which anyone can call, contains a vulnerability. It follows a wrong CEI order: it uses `functionCallWithValue()` to perform interactions before checking if the operation id is ready for execution.

```solidity
for (uint8 i = 0; i < targets.length; ++i) {
    targets[i].functionCallWithValue(dataElements[i], values[i]);
}

if (getOperationState(id) != OperationState.ReadyForExecution) {
    revert NotReadyForExecution(id);
}
```

In `ClimberTimelock`, using `Address for address` enables the `functionCallWithValue()` function. This allows the contract to call a function on a target contract. At this time, the `msg.sender` seen by the target is the contract that initiated the call.

```solidity
function functionCallWithValue(address target, bytes memory data, uint256 value) internal returns (bytes memory) {
    if (address(this).balance < value) {
        revert Errors.InsufficientBalance(address(this).balance, value);
    }
    (bool success, bytes memory returndata) = target.call{value: value}(data);
    return verifyCallResultFromTarget(target, success, returndata);
}
```

So we can construct the parameters for the `schedule()` function as follows:

### Attack Steps

1. **Set Delay to Zero** — Call `updateDelay()` to set the delay to `0`, which allows the new schedule to become effective immediately.
2. **Grant `PROPOSER_ROLE`** — Target the `ClimberTimelock` contract to call `grantRole()` and give the attack contract the `PROPOSER_ROLE`.
3. **Schedule via Malicious Contract** — Use the malicious contract to call `schedule()` with all `targets` and `dataElements` arrays to get a valid ID for execution.
4. **Upgrade to Malicious Implementation** — Because our implementation does not have an external `setSweeper()` function, we upgrade the logic to a malicious contract where we can set a `sweepFunds()` function.
5. **Sweep Funds** — Call `sweepFunds()` to sweep all the money to ourselves.

The `execute()` function’s **wrong CEI order** lets you grant yourself permissions and upgrade the vault proxy to a malicious implementation to sweep all funds in a single transaction.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/climber/Climber.t.sol)


## 13 Wallet Mining

**Related Concepts:** `Storage Slot Collision` · `Initializable Pattern` · `Proxy Pattern` · `CREATE2`

> There are 20 million DVT tokens transferred to a Safe Proxy address that has not yet been deployed. As a result, the funds are currently locked. We need to determine the specific nonce required to deploy the contract at that exact address and recover the funds.

**The four contracts involved and their roles:**
- **AuthorizerFactory** — deploys the `TransparentProxy`, deploys `AuthorizerUpgradeable`, and initializes it.
- **TransparentProxy** — the proxy where state and storage live.
- **AuthorizerUpgradeable** — the implementation; checks who is a ward or is authorized.
- **WalletDeployer** — uses the `TransparentProxy` as its authorization check; wards can call `drop()` to deploy a proxy wallet if the caller is authorized.

**Their relationships:**

```
              [[ AUTHORIZER FACTORY ]]
                          |
                DEPLOYS & INITIALIZES
                          |
                          v
               [[ TRANSPARENT PROXY ]] < - - - [[ AUTHORIZER UPGRADEABLE ]]
                (Physical Storage)               (CHECKS WITH can())
                          |                               :
                          |                               :
                    (DEFINES RULE) - - - - - - - - - - - -:
                          |
                          v
[ Wards ] - - -> [[ WALLET DEPLOYER ]]
 (Caller)          (Logic Consumer)
                          |
                    DEPLOYS WALLET
                          |
                          v
                   [ USER WALLET ]
```

### Attack Steps

1. **Find the Nonce — Brute-force the CREATE2 Address**

   CREATE2 deploys to a deterministic address computed as:
   ```
   address = hash(0xff, deployer_address, salt, keccak256(bytecode))
   ```
   When `SafeProxyFactory` deploys a proxy wallet, the salt is calculated as:
   ```solidity
   bytes32 salt = keccak256(abi.encodePacked(keccak256(initializer), nonce));
   ```
   Since the salt and `initCode` are constant, the resulting address is deterministic. We loop over increasing nonce values until the predicted address matches the target deposit address. In this case, the required nonce is **13**.

2. **Exploit the Storage Slot Collision to Re-initialize**

   `AuthorizerUpgradeable` can only be initialized when `needsInit != 0`. There is a storage slot collision between the proxy and the implementation:

   | Slot Index | Proxy (`TransparentProxy`)    | Implementation (`AuthorizerUpgradeable`) |
   | :--------- | :---------------------------- | :--------------------------------------- |
   | **Slot 0** | **`address public upgrader`** | **`uint256 public needsInit`**           |

   When `AuthorizerFactory` deploys the contract, it initializes the implementation (setting Slot 0 → `0`), then asserts it, and finally calls `setUpgrader()` — which writes a non-zero address back into Slot 0:

   ```solidity
   assert(AuthorizerUpgradeable(authorizer).needsInit() == 0); // invariant
   TransparentProxy(payable(authorizer)).setUpgrader(upgrader);
   ```

   This means:
   - Initially, Slot 0 is `msg.sender` (non-zero) → `init()` can be called.
   - `init()` sets Slot 0 to `0`.
   - `setUpgrader()` writes a non-zero address back into Slot 0 → `init()` can be called **again**.

   We exploit this to call `init()` a second time, registering our attack contract as a ward with the target deposit address as the aim. This allows our contract to call `drop()` on `WalletDeployer` and deploy the Safe wallet at `USER_DEPOSIT_ADDRESS`, making the 20 million DVT tokens accessible.

3. **Sign and Transfer the Funds**

   Since we have the user's private key, we create a valid Safe transaction signature to transfer the DVT tokens from the newly deployed wallet to the recovery address. Because we successfully deployed the wallet via `WalletDeployer`, we also receive the **1 ETH** bounty payment. The signing process transforms the transaction intent into a verifiable proof through the following structured workflow:

```
   [[ STEP 1: TRANSACTION INIT ]]
                  |
         [ Define Target & Data ]
         (To, Value, Data, Operation)
                  |
                  v
       [[ STEP 2: STATE FETCHING ]]
                  |
         [ Query Safe Nonce ]  < - - - - [[ SAFE CONTRACT ]]
         (Prevent Replay Attack)            (Storage)
                  |
                  v
       [[ STEP 3: HASH CONSTRUCTION ]]
                  |
         [ getTransactionHash ]
         (EIP-712 Typed Data Hash)
                  |
                  v
       [[ STEP 4: OFFLINE SIGNING ]]
                  |
         [ Sign Hash with Owner Key ] < - [[ PRIVATE KEY ]]
         (Produces {r, s, v})
                  |
                  v
       [[ STEP 5: SIGNATURE PACKING ]]
                  |
         [ Standardize Signature ]
         (Concat: r + s + v)
                  |
                  v
       [[ STEP 6: EXECUTION TRIGGER ]]
                  |
         [ Call execTransaction ] - - - -> [[ SAFE PROXY ]]
         (Pass all Params + Sig)
                  |
                  v
       [[ STEP 7: ON-CHAIN VALIDATION ]]
                  |
         [ checkSignatures ]
         (Recover Signer & Verify Owner)
                  |
                  v
       [[ STEP 8: EXTERNAL CALL ]]
                  |
         [ Safe performs .call() ] - - - -> [[ TARGET CONTRACT ]]
                  |
                  v
       [[ TRANSACTION SUCCESSFUL ]]
```
   

---

**Key Insight — EIP-1967 and Storage Collisions:**

Proxy and implementation share storage — when `delegatecall` is used, slot positions map directly. A naive proxy that declares standard variables (e.g., `address upgrader` at Slot 0) will collide with the implementation's Slot 0 variable. EIP-1967 solves this by storing proxy-internal variables (impl address, admin) in pseudo-random slots derived from `keccak256(...) - 1`, accessed via `assembly`, completely avoiding the sequentially allocated region used by the implementation.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/wallet-mining/WalletMining.t.sol)

## 14 Puppet V3

**Related Concepts:** `Oracle Manipulation` · `AMM` · `Uniswap V3` · `time-weighted average price`

> Uniswap V3 utilizes **TWAP (Time-Weighted Average Price)** instead of the spot price. In this case, the protocol checks the average price over the last 10 minutes. In Uniswap V3, if the price drops out of the concentrated liquidity range, it will experience extreme slippage. Our goal is to drain the pool's WETH liquidity by dumping all our DVT, causing the Uniswap V3 pool to become unbalanced.

### Attack Steps

1. **Determine Swap Direction** — First, we must determine the roles of `token0` and `token1` within the Uniswap V3 pool. This allows us to set the correct swap direction to drain the WETH liquidity by dumping our DVT.

   ```solidity
   bool isdvtToken0 = (uniswapPool.token0() == address(token));
   bool zeroForOne = isdvtToken0;
   ```

2. **Dump DVT via `swap()`** — Next, we perform the swap to exchange DVT for WETH. Our objective is to drain as much WETH as possible by using our entire balance of 110 DVT.

   ```solidity
   /// @notice Swap token0 for token1, or token1 for token0
   /// @param zeroForOne The direction of the swap, true for token0 to token1, false for token1 to token0
   /// @param amountSpecified The amount of the swap, which implicitly configures the swap as exact input (positive), or exact output (negative)
   /// @param sqrtPriceLimitX96 The Q64.96 sqrt price limit. If zero for one, the price cannot be less than this
   /// value after the swap. If one for zero, the price cannot be greater than this value after the swap
   function swap(
       address recipient,
       bool zeroForOne,
       int256 amountSpecified,
       uint160 sqrtPriceLimitX96,
       bytes calldata data
   ) external returns (int256 amount0, int256 amount1);
   ```

   If we swap token0 to token1, the price of token0 will drop; therefore, the limit should be no less than **`TickMath.MIN_SQRT_RATIO + 1`**. Conversely, if we swap token1 to token0, the price of token0 will increase, so the limit should be just below the maximum ratio. Setting the limits this way means there is no effective boundary for the price, allowing us to push it to the absolute extreme.

   ```solidity
   uint160 sqrtPriceLimitX96 = zeroForOne
       ? TickMath.MIN_SQRT_RATIO + 1
       : TickMath.MAX_SQRT_RATIO - 1;
   ```

3. **Warp Time and Borrow** — We need to skip some time to allow the **TWAP** to be recalculated. Because the spot price has dropped to the minimum and stays there for a period of time, the average price will become low enough. This allows us to use all the WETH we obtained from the swap as collateral to borrow the target funds at a significantly lower cost.

In this challenge, Uniswap V3 utilizes **Time-Weighted Average Price (TWAP)** instead of the spot price, calculating the average over a specific time window. In Uniswap V3, if the price drops out of the concentrated liquidity range, the pool will experience extreme slippage due to the lack of available liquidity at those price levels.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/puppet-v3/PuppetV3.t.sol)

## 15 ABI Smuggling

**Related Concepts:** `ABI` · `Calldata Layout` · `Pointer Manipulation`

> In this scenario, the deployer has permissions for `sweepFunds` (privileged), and the player only has permissions for `withdraw`. The goal is to **"smuggle"** the `sweepFunds` function call through a permission check that only expects `withdraw`.

The `execute` function uses `target.functionCall(actionData)` to bypass the `onlySelf` restriction on sensitive functions like `sweepFunds`. To verify permissions, the contract uses an assembly block to read the sub-selector at a **fixed offset of `4 + 32 * 3`**. This calculation is based on the standard ABI layout where:

```
[0-3]    Function Selector for execute(address,bytes)
[4-35]   Parameter 1: address target
[36-67]  Offset: Points to where bytes data starts (since bytes is dynamic, its content isn't stored here)
[68-99]  The length of the bytes actionData
```

Since the `actionData` parameter uses a **dynamic offset**, we can exploit this by constructing a malicious payload that redirects the offset to a different position. This allows us to craft a new calldata with the following layout:

```
[0-3]     Function Selector for execute(address,bytes)
[4-35]    Target Address (vault): We must use functionCall to trigger sweepFunds since it is restricted to onlySelf.
[36-67]   Manipulated Offset uint256(128): Points to byte 132 (4 + 128).
          Since the first 4 bytes are the execute selector, the engine starts counting
          from byte 4 and jumps 128 bytes to skip the "fake" area.
[68-99]   The Ignored Slot uint256(0): In standard ABI, this usually holds the length,
          but the execution engine skips it due to our manipulated offset.
[100-103] Fake ActionData Selector (withdraw):
          The assembly "gatekeeper" reads calldataload(100) and sees this.
          It passes the check because withdraw is permitted.
[104-131] Padding for Alignment new bytes(28): Ensures our "real" payload starts at a
          32-byte word boundary (byte 132) for a clean, valid ABI structure.
[132-163] Real ActionData Length: Solidity jumps here (offset 128) to start decoding
          the actionData. It reads the true length of our malicious payload.
          length = 4 + 32 + 32 = 68
[164-167] Real Malicious Selector sweepFunds: The "smuggled" function that actually executes.
[168-199] Parameter 1: Receiver Address
[200-231] Parameter 2: Token Address
```

**Key Insight:** The `execute` function only checks a **fixed position** for the selector, but the offset can be manipulated. By changing this offset, you can "hide" a malicious call in a spot the gatekeeper never looks at. To fix this, don't rely on fixed calldata offsets — always calculate the position dynamically.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/abi-smuggling/ABISmuggling.t.sol)


## 16 Shards

**Related Concepts:** `Clone` · `mulDivDown` · `mulDivUp`

> `Clones.clone(_feeVaultImplementation)` creates a new contract instance but **does not run the constructor** from the implementation contract. The `initialize` function sets the deployer as the owner of the `feeVault`.

```solidity
feeVault = ShardsFeeVault(Clones.clone(_feeVaultImplementation));
feeVault.initialize(msg.sender, _paymentToken);
```

---

### Vulnerability 1 — Broken Time Check in `cancel`

The `ShardsNFTMarketplace` allows users to call `fill` to partially or fully purchase shards, and `cancel` after a waiting period. **The time logic in `cancel` is wrong** — it uses `||` (OR), so if **any** condition is true it reverts:

```solidity
if (
    purchase.timestamp + CANCEL_PERIOD_LENGTH < block.timestamp
        || block.timestamp > purchase.timestamp + TIME_BEFORE_CANCEL
) revert BadTime();
```

1. If more than 2 days (`CANCEL_PERIOD_LENGTH`) have passed since purchase, it reverts. (Logic Correct)
2. If more than 1 day (`TIME_BEFORE_CANCEL`) has passed since purchase, it reverts. (Logic Wrong)

> **The intended time to cancel should be after 1 day but before 2 days.** The code should revert if it is < 1 day OR > 2 days. Instead, this flaw allows a user to cancel immediately after buying.

---

### Vulnerability 2 — Rounding Asymmetry (`fill` vs `cancel`)

**`fill` — amount paid by user (rounds DOWN, user pays less):**

```solidity
want.mulDivDown(_toDVT(offer.price, _currentRate), offer.totalShards)
// = shards_to_buy * (price * rate / 1e6) / totalShards  [rounded DOWN]
```

**`cancel` — amount refunded to user (rounds UP, user receives more):**

```solidity
purchase.shards.mulDivUp(purchase.rate, 1e6)
// = shards_purchased * rate / 1e6  [rounded UP]
```

When calling fill, the user pays less due to **Round Down**. When calling cancel, the user receives more due to **Round Up**. Combined with the time logic error, an attacker can loop fill and cancel immediately. Each cycle nets a small profit, allowing the attacker to **drain the vault**.

In DeFi development, always **"Round Up"** for user costs and **"Round Down"** for user rewards. This ensures that any rounding error favors the protocol rather than the user.

---

Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/shards/Shards.t.sol)


## 17 Curvy Puppet

**Related Concepts:** `Read-Only Reentrancy` · `Curvy` · `FlashLoan` · `liquidation`

> I’ve created a separate walkthrough for this section. You can check it [here](/WalkThrough/Curvy_Puppet_Walkthrough.md).


## 18 Withdrawal

**Related Concepts:** `token bridge` · `Merkle Tree` · `event Logs`

> The withdrawal process functions like **"peeling an onion"**, where the message is passed layer by layer through the system. Each component — from the L2 event to the L1 Gateway, Forwarder, and finally the Token Bridge — unwraps a layer of data to execute the final withdrawal.

---

### Message Transmission Workflow

```
[[ LAYER 2: ORIGIN STATE ]]
          |
[  User / Player Action (Withdraw)  ]
          |
          v
[      TokenBridge L2     ]
          |
          |--- calls ---> [   L2Handler.sendMessage   ]
                                       |
                          [   L2MessageStore.store    ]
                                       |
                          { Emit Message Event Log }
                          ---------------------------------------------------
                          OUTSIDE MESSAGE:
                          event MessageStored(
                              bytes32 id, 
                              uint256 indexed nonce, 
                              address indexed caller, 
                              address indexed target, 
                              uint256 timestamp, 
                              bytes data
                          );
                          ---------------------------------------------------
                                       |
          +--- (ForwarderData) --------+
          |           |
          |           v
[[ LAYER 1: EXECUTION ENTRY ]]
          |
[    Player / Operator    ]
          |
          v
[       L1Gateway       ]
(  finalizeWithdrawal   )
          |
  { xSender = l2Handler }
          |
          v
[      L1Forwarder      ]
(    forwardMessage     )
-----------------------------------------------------------------------------
FORWARD MESSAGE:
L1Forwarder.forwardMessage(nonce, msg.sender, target, message)
-----------------------------------------------------------------------------
          |
  { context.l2Sender = User }
          |
          v
[     L1TokenBridge     ]
( executeTokenWithdrawal )
-----------------------------------------------------------------------------
FINAL MESSAGE:
executeTokenWithdrawal(address receiver, uint256 amount)
-----------------------------------------------------------------------------
```

---

### Event Log Structure

In Solidity, **an event with more than three indexed parameters stores the additional parameters in the `data` field** rather than the `topics`.

```solidity
event MessageStored(
    bytes32 id, uint256 indexed nonce, address indexed caller, address indexed target, uint256 timestamp, bytes data
);
```

The resulting log structure is as follows:

```json
{
    "topics": [
        cast keccak "MessageStored(bytes32,uint256,address,address,uint256,bytes)",
        uint256 indexed nonce,   // first index
        address indexed caller,  // second index
        address indexed target   // third index
    ],
    "data": id + timestamp + data
}
```

---

### The Anomaly

**An anomaly was found at Index 2 representing 999,000 ETH. This must be prevented:**

```solidity
//   >>> [INDEX 2 ]
//   Final Receiver   : 0xea475d60c118d7058beF4bDd9c32bA51139a74e0
//   Final Amount     : 999000000000000000000000
//   -----------------------------------------
```s

> In the `finalizeWithdrawal` function, the protocol **marks the withdrawal as finalized regardless of whether the external call succeeds**. We provide the correct information to mark the withdrawal as finalized while ensuring the transfer fails due to insufficient balance.

### Attack Steps

1. **Bypass Verification** — As an `OPERATOR_ROLE`, we can bypass `MerkleProof.verify` to initiate a malicious transfer of maximum funds to ourselves.
2. **Execute Finalization** — Call `finalizeWithdrawal` using the specific message information from the log; indexes 0, 1, and 3 will succeed as expected, while **index 2 will fail** due to insufficient balance.
3. **Fund Repayment** — Send the funds back to the `TokenBridge`.


Here is my [solution](https://github.com/theredguild/damn-vulnerable-defi/blob/v4.1.0/test/withdrawal/Withdrawal.t.sol)