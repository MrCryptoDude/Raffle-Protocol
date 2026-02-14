# BRRR Protocol - Mainnet Deployment Checklist

## Final Ownership Model (Fully Decentralized)

| Contract | Initial Owner | Final Owner |
|----------|---------------|-------------|
| RaffleManager | Deployer | DAO Timelock |
| StakingRewards | Deployer | DAO Timelock |
| RpsManager | Deployer | DAO Timelock |
| GasPredictionMarket | Deployer | DAO Timelock |
| LP Position NFT | Deployer | Your hardware wallet |
| BRRR Token | No owner (immutable) | Token holders |

**⚠️ IMPORTANT: Keep deployer ownership until ALL configuration is complete!**

---

## Token Distribution

| Recipient | Amount | Percentage |
|-----------|--------|------------|
| RPS House Treasury | 6,900,000 BRRR | 10% |
| Deployer Wallet | 62,100,000 BRRR | 90% |
| **Total Supply** | **69,000,000 BRRR** | **100%** |

---

## Pre-Deployment Checklist

- [ ] Clean machine or VM (optional but recommended)
- [ ] Foundry installed and updated (`foundryup`)
- [ ] Wallet encrypted with `cast wallet import`
- [ ] Deployment wallet funded with ~0.1 ETH on Base Mainnet
- [ ] Hardware wallet ready for LP NFT transfer
- [ ] RNG/VRF adapter address ready (Chainlink VRF on Base)
- [ ] Reviewed all contract code
- [ ] All tests passing (`forge test`)

---

## Phase 1: Encrypt Your Wallet

```bash
# Import your private key with encryption
cast wallet import brrr-deployer --interactive

# Enter your private key when prompted
# Set a strong password (you'll need it for each deployment command)

# Verify it worked
cast wallet list
```

---

## Phase 2: Create Environment File

```bash
cp .env.mainnet.example .env.mainnet
```

Edit `.env.mainnet`:
```bash
# Required
USDC_ADDRESS=0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913
RNG_ADDRESS=<your-vrf-adapter-address>

# Governance Parameters (recommended defaults)
TIMELOCK_DELAY_SECONDS=86400
VOTING_DELAY_BLOCKS=21600
VOTING_PERIOD_BLOCKS=151200
PROPOSAL_THRESHOLD=100000000000000000000000
QUORUM_PERCENT=4
```

---

## Phase 3: Deploy Core Contracts

```bash
source .env.mainnet

forge script script/DeployMainnet.s.sol:DeployMainnet \
  --rpc-url https://mainnet.base.org \
  --account brrr-deployer \
  --broadcast \
  --verify
```

**Record deployed addresses:**
| Contract | Address |
|----------|---------|
| BRRR Token | |
| StakingRewards | |
| RaffleManager | |
| RpsManager | |
| GasPredictionMarket | |
| VRF Adapter | |
| BRRRTimelock | |
| BRRRGovernor | |

---

## Phase 4: Configure Protocol (AS DEPLOYER - BEFORE DAO TRANSFER!)

### 4.1 Whitelist Distributors on StakingRewards

```bash
# RaffleManager can distribute USDC rewards
cast send <STAKING_REWARDS> \
  "setUSDCDistributor(address,bool)" <RAFFLE_MANAGER> true \
  --account brrr-deployer \
  --rpc-url https://mainnet.base.org

# GasPredictionMarket can distribute USDC rewards
cast send <STAKING_REWARDS> \
  "setUSDCDistributor(address,bool)" <GAS_PREDICTION_MARKET> true \
  --account brrr-deployer \
  --rpc-url https://mainnet.base.org

# RpsManager distributes BRRR (should be set in deployment, verify it)
cast call <STAKING_REWARDS> "rewardsDistributorBRRR()" --rpc-url https://mainnet.base.org
# Should return <RPS_MANAGER>
```

### 4.2 Add Liquidity

```bash
# Wrap ETH to WETH
cast send 0x4200000000000000000000000000000000000006 \
  --value 0.5ether \
  --account brrr-deployer \
  --rpc-url https://mainnet.base.org

# Set BRRR address
export BRRR=<your-brrr-token-address>

# Add liquidity
forge script script/AddLiquidity.s.sol:AddLiquidity \
  --rpc-url https://mainnet.base.org \
  --account brrr-deployer \
  --broadcast
```

**Record LP Token ID:** `__________________________`

### 4.3 Register Chainlink Automation

Go to [automation.chain.link](https://automation.chain.link) and register upkeeps:

| Contract | Function | Interval |
|----------|----------|----------|
| StakingRewards | `rollEpochIfReady()` | 1 hour |
| RaffleManager | `performUpkeep()` | 5 minutes |
| RpsManager | `performUpkeep()` | 1 minute |
| GasPredictionMarket | `performUpkeep()` | 30 seconds |

**Record forwarder addresses:**
| Contract | Forwarder Address |
|----------|-------------------|
| StakingRewards | |
| RaffleManager | |
| RpsManager | |
| GasPredictionMarket | |

### 4.4 Set Automation Forwarders

```bash
cast send <STAKING_REWARDS> "setAutomationForwarder(address)" <FORWARDER> \
  --account brrr-deployer --rpc-url https://mainnet.base.org

cast send <RAFFLE_MANAGER> "setAutomationForwarder(address)" <FORWARDER> \
  --account brrr-deployer --rpc-url https://mainnet.base.org

cast send <RPS_MANAGER> "setAutomationForwarder(address)" <FORWARDER> \
  --account brrr-deployer --rpc-url https://mainnet.base.org

cast send <GAS_PREDICTION_MARKET> "setAutomationForwarder(address)" <FORWARDER> \
  --account brrr-deployer --rpc-url https://mainnet.base.org
```

---

## Phase 5: Test Everything (BEFORE DAO TRANSFER!)

- [ ] Test small raffle deposit works
- [ ] Test RPS game works (play + settle)
- [ ] Test gas prediction works
- [ ] Test staking works (stake BRRR)
- [ ] Test claiming rewards
- [ ] Verify Chainlink Automation is triggering
- [ ] Check all fees are flowing to StakingRewards

**⚠️ DO NOT PROCEED until everything works!**

---

## Phase 6: Transfer Ownership to DAO

**Only do this after Phase 5 is 100% complete!**

Create `.env.transfer`:
```bash
TIMELOCK=<your-timelock-address>
STAKING_REWARDS=<address>
RPS_MANAGER=<address>
GAS_PREDICTION_MARKET=<address>
RAFFLE_MANAGER=<address>

# Transfer LP to your hardware wallet
LP_RECIPIENT=<your-hardware-wallet-address>
UNISWAP_POSITION_MANAGER=0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1
LP_TOKEN_ID=<your-lp-nft-id>
```

```bash
source .env.transfer

forge script script/TransferOwnershipToDAO.s.sol:TransferOwnershipToDAO \
  --rpc-url https://mainnet.base.org \
  --account brrr-deployer \
  --broadcast
```

---

## Phase 7: Verify Ownership Transfers

```bash
# All should return the TIMELOCK address
cast call <STAKING_REWARDS> "owner()" --rpc-url https://mainnet.base.org
cast call <RPS_MANAGER> "owner()" --rpc-url https://mainnet.base.org
cast call <GAS_PREDICTION_MARKET> "owner()" --rpc-url https://mainnet.base.org
cast call <RAFFLE_MANAGER> "owner()" --rpc-url https://mainnet.base.org

# LP NFT should be in your hardware wallet
cast call 0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1 \
  "ownerOf(uint256)" <LP_TOKEN_ID> --rpc-url https://mainnet.base.org
```

---

## Phase 8: Transfer Your BRRR to Hardware Wallet

```bash
# Move your BRRR tokens out of deployer wallet
cast send <BRRR_TOKEN> "transfer(address,uint256)" \
  <YOUR_HARDWARE_WALLET> \
  <AMOUNT_IN_WEI> \
  --account brrr-deployer \
  --rpc-url https://mainnet.base.org
```

---

## Phase 9: Update Frontend

Update `.env.local`:
```bash
NEXT_PUBLIC_CHAIN_ID=8453
NEXT_PUBLIC_RPC_URL=https://mainnet.base.org

NEXT_PUBLIC_USDC=0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913
NEXT_PUBLIC_RAFFLE=<BRRR_TOKEN>
NEXT_PUBLIC_STAKING=<STAKING_REWARDS>
NEXT_PUBLIC_MANAGER=<RAFFLE_MANAGER>
NEXT_PUBLIC_RPS=<RPS_MANAGER>
NEXT_PUBLIC_GAS_PREDICTION_MARKET=<GAS_PREDICTION_MARKET>
NEXT_PUBLIC_VRF_ADAPTER=<VRF_ADAPTER>
NEXT_PUBLIC_GOVERNOR=<GOVERNOR>
NEXT_PUBLIC_TIMELOCK=<TIMELOCK>
```

---

## Final Security State

| Asset | Location | Risk if deployer key leaks |
|-------|----------|---------------------------|
| All contracts | DAO Timelock | ✅ Safe |
| LP Position | Hardware wallet | ✅ Safe |
| BRRR tokens | Hardware wallet | ✅ Safe |
| Deployer wallet | Empty (just ETH dust) | ✅ Nothing valuable |

---

## Summary: Deployment Order

```
┌─────────────────────────────────────────────────────────────┐
│  1. DEPLOY          Deployer owns everything                │
├─────────────────────────────────────────────────────────────┤
│  2. CONFIGURE       Set distributors, forwarders, LP        │
│                     (Still as deployer - fast changes!)     │
├─────────────────────────────────────────────────────────────┤
│  3. TEST            Make sure everything works              │
├─────────────────────────────────────────────────────────────┤
│  4. TRANSFER        Give ownership to DAO                   │
│                     Move LP NFT to hardware wallet          │
│                     Move BRRR to hardware wallet            │
├─────────────────────────────────────────────────────────────┤
│  5. DONE            Deployer wallet is now worthless        │
│                     Protocol is fully decentralized         │
└─────────────────────────────────────────────────────────────┘
```

**Key insight:** You NEED deployer control during setup because:
- Setting distributors requires `onlyOwner`
- Setting forwarders requires `onlyOwner`
- Any fix/tweak requires `onlyOwner`

After DAO transfer, every change takes 4+ days via governance!
