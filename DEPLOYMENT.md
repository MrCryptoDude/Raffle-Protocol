# BRRR Protocol - Deployment Guide

## Overview

The BRRR Protocol consists of multiple revenue-generating mechanisms that reward BRRR token stakers:

| Contract | Revenue | Reward Token |
|----------|---------|--------------|
| RaffleManager | 5% of pot | USDC |
| RpsManager | 1% of bets | BRRR |
| GasPredictionMarket | 0.3% of bets | USDC |

All revenue flows to `StakingRewards.sol` where BRRR stakers earn dual rewards (USDC + BRRR).

## Quick Start (Base Sepolia Testnet)

### Step 1: Deploy Raffle Protocol

```bash
cd raffle-protocol

# Set up environment
export RPC_URL="https://base-sepolia.g.alchemy.com/v2/YOUR_KEY"
export PRIVATE_KEY="your_private_key"

# Deploy (dry run first)
forge script script/Deploy.s.sol:Deploy --rpc-url $RPC_URL

# Deploy for real
forge script script/Deploy.s.sol:Deploy --rpc-url $RPC_URL --private-key $PRIVATE_KEY --broadcast
```

### Step 2: Deploy Gas Prediction Market

```bash
cd gas-prediction-protocol

# Set environment from Step 1 output
export USDC=0x...          # From Deploy output
export STAKING_REWARDS=0x... # From Deploy output
export FEE_BPS=30           # 0.3%
export INITIAL_STRIKE_WEI=0 # Use current basefee

# Deploy
forge script script/Deploy.s.sol:Deploy --rpc-url $RPC_URL --private-key $PRIVATE_KEY --broadcast
```

### Step 3: Configure GasPredictionMarket as USDC Distributor

```bash
# Option A: Use ConfigureStaking script
export GAS_PREDICTION_MARKET=0x... # From Step 2 output
forge script script/Deploy.s.sol:ConfigureStaking --rpc-url $RPC_URL --private-key $PRIVATE_KEY --broadcast

# Option B: Call directly via cast
cast send $STAKING_REWARDS "setUSDCDistributor(address,bool)" $GAS_PREDICTION_MARKET true --rpc-url $RPC_URL --private-key $PRIVATE_KEY
```

### Step 4: Update Frontend

Create/update `raffle-frontend/.env.local`:

```env
NEXT_PUBLIC_CHAIN_ID=84532
NEXT_PUBLIC_RPC_URL=https://base-sepolia.g.alchemy.com/v2/YOUR_KEY
NEXT_PUBLIC_L1_RPC_URL=https://ethereum-sepolia.publicnode.com

NEXT_PUBLIC_USDC=0x...
NEXT_PUBLIC_RAFFLE=0x...  # BRRR token
NEXT_PUBLIC_STAKING=0x...
NEXT_PUBLIC_VRF_ADAPTER=0x...
NEXT_PUBLIC_MANAGER=0x...
NEXT_PUBLIC_RPS=0x...
NEXT_PUBLIC_GAS_PREDICTION_MARKET=0x...
```

### Step 5: Run Frontend

```bash
cd raffle-frontend
npm install
npm run dev
```

---

## Contract Deployment Order

The contracts must be deployed in this order due to dependencies:

```
1. MockUSDC (or use existing USDC)
   └── No dependencies
   
2. BRRR Token
   └── No dependencies
   
3. StakingRewards
   ├── Needs: BRRR (staking token)
   ├── Needs: USDC (reward token A)
   └── Needs: BRRR (reward token B)
   
4. MockRNG (or Chainlink VRF)
   └── No dependencies
   
5. RaffleManager
   ├── Needs: USDC
   ├── Needs: StakingRewards
   └── Needs: RNG
   
6. RpsManager
   ├── Needs: BRRR
   ├── Needs: StakingRewards
   └── Needs: RNG
   
7. GasPredictionMarket
   ├── Needs: L1Block predeploy (0x4200...0015)
   ├── Needs: USDC
   └── Needs: StakingRewards

8. Configure Distributors
   ├── StakingRewards.setRewardsDistributorUSDC(RaffleManager)
   ├── StakingRewards.setUSDCDistributor(GasPredictionMarket, true)
   └── StakingRewards.setRewardsDistributorBRRR(RpsManager)
```

---

## Production Deployment Checklist

### Pre-Deployment

- [ ] Audit all contracts
- [ ] Set up Chainlink VRF subscription
- [ ] Determine initial BRRR token distribution
- [ ] Set up multisig for ownership
- [ ] Get real USDC address for target chain

### Deployment

- [ ] Deploy BRRR token → multisig receives supply
- [ ] Deploy StakingRewards → owned by multisig
- [ ] Deploy Chainlink VRF adapter
- [ ] Deploy RaffleManager → owned by multisig
- [ ] Deploy RpsManager → owned by multisig
- [ ] Deploy GasPredictionMarket
- [ ] Configure all distributors
- [ ] Fund RpsManager treasury with BRRR
- [ ] Verify all contracts on block explorer

### Post-Deployment

- [ ] Test all user flows on mainnet
- [ ] Set up monitoring/alerts
- [ ] Update frontend with production addresses
- [ ] Enable production RPC endpoints

---

## Environment Variables Reference

### raffle-protocol/Deploy.s.sol

| Variable | Required | Description |
|----------|----------|-------------|
| `DEPLOYER_ADDRESS` | No | Contract owner (defaults to msg.sender) |
| `USDC_ADDRESS` | No | Existing USDC (deploys mock if not set) |
| `RNG_ADDRESS` | No | Existing RNG/VRF (deploys mock if not set) |

### gas-prediction-protocol/Deploy.s.sol

| Variable | Required | Description |
|----------|----------|-------------|
| `USDC` | Yes | USDC token address |
| `STAKING_REWARDS` | Yes | StakingRewards contract |
| `FEE_BPS` | No | Fee in basis points (default: 30) |
| `INITIAL_STRIKE_WEI` | No | Initial strike in wei (default: 0 = basefee) |

---

## Network Configuration

### Base Sepolia (Testnet)

```
Chain ID: 84532
RPC: https://sepolia.base.org
L1Block Predeploy: 0x4200000000000000000000000000000000000015
Explorer: https://sepolia.basescan.org
```

### Base Mainnet

```
Chain ID: 8453
RPC: https://mainnet.base.org
L1Block Predeploy: 0x4200000000000000000000000000000000000015
USDC: 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913
Explorer: https://basescan.org
```

---

## Verification

After deployment, verify contracts:

```bash
# Verify BRRR
forge verify-contract $BRRR_ADDRESS BRRR \
  --constructor-args $(cast abi-encode "constructor(string,string,address)" "BRRR" "BRRR" $DEPLOYER) \
  --chain base-sepolia

# Verify StakingRewards
forge verify-contract $STAKING_ADDRESS StakingRewards \
  --constructor-args $(cast abi-encode "constructor(address,address,address,address)" $BRRR $USDC $BRRR $DEPLOYER) \
  --chain base-sepolia

# etc...
```

---

## Troubleshooting

### "NOT_DIST_USDC" / "NOT_DIST_BRRR"

The calling contract isn't authorized as a distributor. Fix:
```bash
cast send $STAKING "setUSDCDistributor(address,bool)" $CONTRACT true
```

### Gas Prediction "PrevRoundNotFinalized"

Rounds must be finalized sequentially. Finalize round 0 before round 1, etc.

### RPS "house treasury low"

RpsManager needs BRRR tokens to cover potential payouts:
```bash
cast send $BRRR "transfer(address,uint256)" $RPS_MANAGER 100000000000000000000000
```

---

## Support

- Discord: https://discord.gg/WabmjKKx56
- X/Twitter: https://x.com/OrdinalPrinter
