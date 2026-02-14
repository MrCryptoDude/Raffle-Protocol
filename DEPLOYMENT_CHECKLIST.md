# BRRR Protocol - Deployment Checklist

## Overview

This is a fully decentralized DeFi protocol with:
- **Chainlink VRF** for provably fair randomness
- **Chainlink Automation** for automatic game settlement
- **DAO Governance** for protocol control

---

## Pre-Deployment Requirements

- [ ] Foundry installed (`foundryup`)
- [ ] Wallet encrypted with `cast wallet import brrr-deployer --interactive`
- [ ] Deployment wallet funded with ETH (~0.1 ETH for testnet, ~0.5 ETH for mainnet)
- [ ] Chainlink VRF Subscription created and funded with LINK
- [ ] All tests passing (`forge test`)

---

## Phase 1: Deploy VRF Adapter

**Create VRF Subscription:**
1. Go to [vrf.chain.link](https://vrf.chain.link/)
2. Select network (Base Mainnet or Sepolia)
3. Create Subscription → Note the **Subscription ID**
4. Fund with LINK tokens (5-10 LINK)

**Deploy VRFAdapter:**
```bash
cd ~/Foundry-projects/raffle-protocol

# Set your subscription ID
export VRF_SUB_ID=<your-subscription-id>

# Deploy
forge script script/DeployVRFAdapter.s.sol:DeployVRFAdapter \
  --rpc-url <RPC_URL> \
  --account brrr-deployer \
  --sender <YOUR_ADDRESS> \
  --broadcast
```

**Add VRFAdapter as Consumer:**
1. Go back to vrf.chain.link
2. Select your subscription
3. Add consumer: `<VRF_ADAPTER_ADDRESS>`

**Record:** VRF Adapter Address: `__________________________`

---

## Phase 2: Deploy Core Protocol

```bash
# Set required env vars
export USDC_ADDRESS=<usdc-address>
export RNG_ADDRESS=<vrf-adapter-address>

# Deploy
forge script script/Deploy.s.sol:Deploy \
  --rpc-url <RPC_URL> \
  --account brrr-deployer \
  --sender <YOUR_ADDRESS> \
  --broadcast
```

**Record addresses:**
| Contract | Address |
|----------|---------|
| BRRR | |
| StakingRewards | |
| RaffleManager | |
| RpsManager | |
| Timelock | |
| Governor | |

---

## Phase 3: Deploy GasPredictionMarket

```bash
cd ~/Foundry-projects/gas-prediction-protocol

# Set env vars to match new deployment
export USDC_ADDRESS=<from-phase-2>
export STAKING_ADDRESS=<from-phase-2>

# Deploy
forge script script/Deploy.s.sol:Deploy \
  --rpc-url <RPC_URL> \
  --account brrr-deployer \
  --sender <YOUR_ADDRESS> \
  --broadcast
```

**Whitelist as distributor:**
```bash
cast send <STAKING_REWARDS> \
  "setUSDCDistributor(address,bool)" <GAS_PREDICTION_MARKET> true \
  --account brrr-deployer \
  --rpc-url <RPC_URL>
```

**Record:** GasPredictionMarket: `__________________________`

---

## Phase 4: Setup Chainlink Automation

Go to [automation.chain.link](https://automation.chain.link) and register upkeeps:

| Contract | Check Interval | Forwarder Address |
|----------|----------------|-------------------|
| StakingRewards | 1 hour | |
| RaffleManager | 5 minutes | |
| RpsManager | 1 minute | |
| GasPredictionMarket | 30 seconds | |

**Set forwarders on each contract:**
```bash
# StakingRewards
cast send <STAKING_REWARDS> "setAutomationForwarder(address)" <FORWARDER> \
  --account brrr-deployer --rpc-url <RPC_URL>

# RaffleManager
cast send <RAFFLE_MANAGER> "setAutomationForwarder(address)" <FORWARDER> \
  --account brrr-deployer --rpc-url <RPC_URL>

# RpsManager
cast send <RPS_MANAGER> "setAutomationForwarder(address)" <FORWARDER> \
  --account brrr-deployer --rpc-url <RPC_URL>

# GasPredictionMarket
cast send <GAS_PREDICTION_MARKET> "setAutomationForwarder(address)" <FORWARDER> \
  --account brrr-deployer --rpc-url <RPC_URL>
```

---

## Phase 5: Test Everything

Before transferring to DAO, verify:

- [ ] Raffle: Buy tickets → pot fills → VRF triggered → winners auto-settled → claim works
- [ ] RPS: Create game → join → commit → reveal → auto-settle → rewards distributed
- [ ] Gas Prediction: Place bet → round ends → auto-settle → rewards distributed
- [ ] Staking: Stake BRRR → fees flow in → claim rewards works
- [ ] Governance: Create proposal → vote → execute (testnet with short timelock)

---

## Phase 6: Transfer Ownership to DAO (Production Only)

**Only after everything works!**

```bash
# Set env vars
export TIMELOCK=<timelock-address>
export STAKING_REWARDS=<address>
export RPS_MANAGER=<address>
export GAS_PREDICTION_MARKET=<address>
export RAFFLE_MANAGER=<address>

# Optional: Transfer LP to hardware wallet
export LP_RECIPIENT=<hardware-wallet>
export UNISWAP_POSITION_MANAGER=0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1
export LP_TOKEN_ID=<nft-id>

# Execute transfer
forge script script/TransferOwnershipToDAO.s.sol:TransferOwnershipToDAO \
  --rpc-url <RPC_URL> \
  --account brrr-deployer \
  --broadcast
```

**Verify ownership:**
```bash
# All should return TIMELOCK address
cast call <STAKING_REWARDS> "owner()" --rpc-url <RPC_URL>
cast call <RPS_MANAGER> "owner()" --rpc-url <RPC_URL>
cast call <GAS_PREDICTION_MARKET> "owner()" --rpc-url <RPC_URL>
cast call <RAFFLE_MANAGER> "owner()" --rpc-url <RPC_URL>
```

---

## Phase 7: Update Frontend

```bash
# .env.local
NEXT_PUBLIC_CHAIN_ID=<8453 or 84532>
NEXT_PUBLIC_USDC=<address>
NEXT_PUBLIC_BRRR=<address>
NEXT_PUBLIC_STAKING=<address>
NEXT_PUBLIC_VRF_ADAPTER=<address>
NEXT_PUBLIC_MANAGER=<address>
NEXT_PUBLIC_RPS=<address>
NEXT_PUBLIC_GAS_PREDICTION_MARKET=<address>
NEXT_PUBLIC_TIMELOCK=<address>
NEXT_PUBLIC_GOVERNOR=<address>
```

---

## Security Summary

| Asset | Final Owner | If deployer key leaks |
|-------|-------------|----------------------|
| All contracts | DAO Timelock | ✅ Safe |
| LP Position | Hardware wallet | ✅ Safe |
| BRRR tokens | Transfer to hardware wallet | ✅ Safe |
| Deployer wallet | Empty | Nothing to steal |

---

## Network Details

### Base Mainnet (Chain ID: 8453)
- USDC: `0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913`
- WETH: `0x4200000000000000000000000000000000000006`
- VRF Coordinator: `0xd5D517aBE5cF79B7e95eC98dB0f0277788aFF634`
- Uniswap Position Manager: `0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1`

### Base Sepolia (Chain ID: 84532)
- VRF Coordinator: `0x5C210eF41CD1a72de73bF76eC39637bB0d3d7BEE`
- Uniswap Position Manager: `0x27F971cb582BF9E50F397e4d29a5C7A34f11faA2`
