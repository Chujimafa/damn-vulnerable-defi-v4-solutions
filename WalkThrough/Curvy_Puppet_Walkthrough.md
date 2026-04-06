# Damn Vulnerable DeFi Challenges 17 Curvy Puppet Walkthrough:

In my opinion, this was the most difficult challenge. It took me about four days to work through. Unfortunately, AI can’t really help here, because you need to understand Curve’s internal math, large flash loans, and read-only reentrancy, and then combine them all.

## Exploit: Read-Only Reentrancy:
There is a known issue where removing liquidity from a Curve pool sends funds back to the calling contract, which can trigger read-only reentrancy. See the code below.


```python

def remove_liquidity(
    _amount: uint256,
    _min_amounts: uint256[N_COINS],
) -> uint256[N_COINS]:

    ......

    for i in range(N_COINS):
        value: uint256 = amounts[i] * _amount / total_supply
        assert value >= _min_amounts[i], "Withdrawal resulted in fewer coins than expected"

        amounts[i] = value
        if i == 0:
@>           raw_call(msg.sender, b"", value=value)
        else:
            assert ERC20(self.coins[1]).transfer(msg.sender, value)

    ......

```

The vulnerability is triggered by the line `raw_call(msg.sender, b"", value=value)`. This sends ETH to your contract and immediately triggers your `receive()` function before the pool finishes its state update.

At this point, the pool’s ETH balance has already decreased, while the `remove_liquidity` operation is still in progress. When the lending protocol calculates the LP token price using:

```
Price = D / Total Supply
```

the invariant (D) is computed from temporarily inconsistent balances. Because a large amount of liquidity is withdrawn at once, the asset ratios become distorted, resulting in an incorrect invariant value. This leads to an artificially depressed LP token price.Consequently, positions may be liquidated during the callback, while the price is temporarily manipulated.

## The Math
You have `200 ETH`, while the pool holds `34,543 ETH` and `35,548 stETH`. With only 200 ETH, you cannot meaningfully impact the pool price. The 200 ETH is reserved to cover the flash loan fee. This raises the question: how much do we need to borrow via a flash loan?

here is **the math**:


``` javascript 
collateralValue = getCollateralValue(collateralAmount) * 100;
borrowValue = getBorrowValue(borrowAmount) * 175;

collateralValue = 2500*10*100;
borrowValue = 4000 *LP_Token_get_virtual_price * 175

```
For a successful liquidation, `borrowValue` must exceed `collateralValue`.
Under normal conditions, `LP_Token_get_virtual_price` remains close to `1`. However, the current pool value is `1.096`. With this value, `borrowValue` is approximately `767,200`, while `collateralValue` remains fixed at `2,500,000`, since it relies on the oracle price.Therefore, to enable liquidation, borrowValue must be greater than 2,500,000. This implies that `LP_Token_get_virtual_price` would need to exceed **3.57**.

Compared to the current value (1.096), this requires an increase by a factor of at least:

```
3.58 / 1.096 ≈ 3.26
```
In other words, the virtual price must be inflated by approximately **3.26×**.

## FlashLoan

The main challenge was determining the required flash loan size. After many attempts, I concluded that inflating the LP token price by 3.26× could only be achieved through a combination of `liquidity removal` and a `read-only reentrancy` attack.To produce such a price distortion, the amount of tokens introduced into the pool must be at least `3.27×` the pool’s existing liquidity. Additionally, the ratio between the two assets must also exceed `3.27×`. This requirement stems directly from the LP token pricing formula.

Consequently, we need to inject at least `210,000 ETH and stETH in total`, with an asset ratio `greater than 3.26`.

I evaluated multiple liquidity sources. The Uniswap pools did not provide sufficient depth, which would have required borrowing from four or five different pools. Instead, I examined alternative solutions. The `Aave V2 pool` holds `173,429 stETH`, which can be borrowed entirely. Supplementing this with an additional `53,000 WETH` is sufficient to execute the attack. 

I did not borrow the full WETH amount from the Aave V2 pool because the `200 ETH` I held would not have been sufficient to cover the flash loan fee. Instead, I borrowed `37,991 WETH` from `Balancer`, where flash loans are `fee-free`, and only `15,000 WETH` from `Aave V2`. In retrospect, the attack would still have been profitable, and the proceeds should have been enough to pay the flash loan fee even if the entire `53,000 WETH` had been borrowed from `Aave V2` (this will be explained later).

Once the math is understood, the execution becomes clearer. The attack requires two `nested flash loans`, where one flash loan call triggers another. It is therefore much simpler to source the required capital from a single pool rather than combining four or five separate flash loans, which would significantly complicate the logic.If borrowing the entire amount from Aave V2 were feasible, only one flash loan would be needed. However, I additionally used Balancer due to concerns about fee coverage.

## Price Manipulation Phase
Now that sufficient capital is available, price manipulation becomes feasible. The strategy is to deposit the entire borrowed amount into the pool, mint LP tokens, and induce an imbalance. Subsequently, liquidity is removed using all LP tokens, withdrawing ETH and stETH.

Before determining the correct flash loan amount, I was stuck for quite some time due to insufficient liquidity. I tried multiple withdrawal strategies, including those suggested by AI. For example, removing a single asset or performing an imbalanced withdrawal can increase the LP token price. However, these approaches proved ineffective. Curve pools penalize imbalance, which leads to `slippage losses`. The optimal solution was simply to remove liquidity when the pool was already imbalanced. This automatically returned stETH and WETH in the following ratio:

```
 ETHReturned: 66998929949078182703603
 stETHReturned: 159587456476655875134694
```
At this point, the LP token price will reach 3.58, allowing a successful liquidation.

After completing the liquidation, you need to exchange some ETH for stETH to repay the borrowed stETH flash loan. However, there was a detail I hadn’t considered initially, which only became clear by the end of the process: since the Curve pool contains more stETH than ETH, ETH is relatively `more expensive` in the pool. As a result, you can obtain enough stETH to repay the flash loan using less ETH. This mechanism is exactly what allows you to borrow the full 53,000 WETH from Aave V2.

Huh, it took a lot of math and trial-and-error to finally solve this. Here is my [solution](https://github.com/Chujimafa/damn-vulnerable-defi-v4.1.0-solutions/blob/master/test/curvy-puppet/CurvyPuppetAttacker.sol).





