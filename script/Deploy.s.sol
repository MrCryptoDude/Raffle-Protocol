// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Script.sol";
import {BRRR} from "../src/BRRR.sol";
import {StakingRewards} from "../src/StakingRewards.sol";
import {RaffleManager} from "../src/RaffleManager.sol";
import {RpsManager} from "../src/RpsManager.sol";
import {BRRRGovernor} from "../src/BRRRGovernor.sol";
import {BRRRTimelock} from "../src/BRRRTimelock.sol";
import {IVotes} from "openzeppelin-contracts/contracts/governance/utils/IVotes.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";

/**
 * @title Deploy
 * @notice Production deployment for Base Mainnet and Base Sepolia
 * 
 * REQUIREMENTS:
 * =============
 * - USDC_ADDRESS: USDC token address (mainnet: 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913)
 * - RNG_ADDRESS: Deployed VRFAdapter address (from DeployVRFAdapter.s.sol)
 * 
 * OWNERSHIP MODEL (Initial - deployer controls everything for setup):
 * ====================================================================
 * - All contracts owned by deployer initially
 * - After setup complete, run TransferOwnershipToDAO.s.sol to decentralize
 * 
 * TOKEN DISTRIBUTION:
 * ===================
 * - 10% to RPS House Treasury (6.9M BRRR)
 * - 90% to Deployer wallet (62.1M BRRR)
 * 
 * Usage:
 *   # Testnet
 *   forge script script/Deploy.s.sol:Deploy \
 *     --rpc-url https://sepolia.base.org \
 *     --account brrr-deployer \
 *     --sender <YOUR_ADDRESS> \
 *     --broadcast
 *
 *   # Mainnet
 *   forge script script/Deploy.s.sol:Deploy \
 *     --rpc-url https://mainnet.base.org \
 *     --account brrr-deployer \
 *     --sender <YOUR_ADDRESS> \
 *     --broadcast --verify
 */
contract Deploy is Script {
    // Base Mainnet Constants
    uint256 constant BASE_MAINNET_CHAIN_ID = 8453;
    uint256 constant BASE_SEPOLIA_CHAIN_ID = 84532;
    address constant BASE_MAINNET_USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant WETH = 0x4200000000000000000000000000000000000006;
    
    // Token distribution (Total: 69M BRRR)
    uint256 constant TOTAL_SUPPLY = 69_000_000 * 1e18;
    uint256 constant RPS_TREASURY_PERCENT = 10; // 10% = 6.9M BRRR
    
    // Deployed addresses
    address public usdc;
    address public brrr;
    address public staking;
    address public rng;
    address public raffleManager;
    address public rpsManager;
    address public timelock;
    address public governor;

    function run() external {
        address deployer = msg.sender;
        
        // Load required config
        usdc = vm.envAddress("USDC_ADDRESS");
        rng = vm.envAddress("RNG_ADDRESS");
        
        require(usdc != address(0), "USDC_ADDRESS required");
        require(rng != address(0), "RNG_ADDRESS required - deploy VRFAdapter first");
        
        // Governance params (with defaults)
        uint256 timelockDelay = vm.envOr("TIMELOCK_DELAY_SECONDS", uint256(86400)); // 24h default
        uint48 votingDelay = uint48(vm.envOr("VOTING_DELAY_BLOCKS", uint256(21600))); // ~12h
        uint32 votingPeriod = uint32(vm.envOr("VOTING_PERIOD_BLOCKS", uint256(151200))); // ~3.5 days
        uint256 proposalThreshold = vm.envOr("PROPOSAL_THRESHOLD", uint256(100_000)) * 1e18;
        uint256 quorumPercent = vm.envOr("QUORUM_PERCENT", uint256(4));

        // Testnet: shorter timelock for testing
        if (block.chainid == BASE_SEPOLIA_CHAIN_ID) {
            timelockDelay = vm.envOr("TIMELOCK_DELAY_SECONDS", uint256(60)); // 1 min for testnet
        }

        // Calculate token distribution
        uint256 rpsAmount = (TOTAL_SUPPLY * RPS_TREASURY_PERCENT) / 100;  // 6.9M BRRR
        uint256 deployerAmount = TOTAL_SUPPLY - rpsAmount;                 // 62.1M BRRR

        console.log("==========================================");
        console.log("      BRRR PROTOCOL - DEPLOYMENT          ");
        console.log("==========================================");
        console.log("");
        
        if (block.chainid == BASE_MAINNET_CHAIN_ID) {
            console.log("Network: BASE MAINNET");
            require(usdc == BASE_MAINNET_USDC, "Must use canonical Base USDC on mainnet");
        } else if (block.chainid == BASE_SEPOLIA_CHAIN_ID) {
            console.log("Network: BASE SEPOLIA (Testnet)");
        } else {
            revert("Unsupported chain - use Base Mainnet or Sepolia");
        }
        
        console.log("");
        console.log("Deployer:", deployer);
        console.log("USDC:", usdc);
        console.log("VRF Adapter (RNG):", rng);
        console.log("");
        console.log("TOKEN DISTRIBUTION:");
        console.log("  - RPS Treasury: ", rpsAmount / 1e18, "BRRR (10%)");
        console.log("  - Your Wallet:  ", deployerAmount / 1e18, "BRRR (90%)");
        console.log("");

        vm.startBroadcast();

        // ===========================================
        // DEPLOY CONTRACTS
        // ===========================================
        
        // 1. BRRR Token (minted to deployer)
        console.log("[1/7] Deploying BRRR token...");
        BRRR brrrToken = new BRRR("BRRR", "BRRR", deployer);
        brrr = address(brrrToken);
        console.log("      BRRR:", brrr);

        // 2. StakingRewards
        console.log("[2/7] Deploying StakingRewards...");
        StakingRewards stakingRewards = new StakingRewards(brrr, usdc, brrr, deployer);
        staking = address(stakingRewards);
        console.log("      StakingRewards:", staking);

        // 3. RaffleManager
        console.log("[3/7] Deploying RaffleManager...");
        RaffleManager raffle = new RaffleManager(usdc, staking, rng, deployer);
        raffleManager = address(raffle);
        console.log("      RaffleManager:", raffleManager);

        // 4. RpsManager
        console.log("[4/7] Deploying RpsManager...");
        RpsManager rps = new RpsManager(brrr, rng, staking, deployer);
        rpsManager = address(rps);
        console.log("      RpsManager:", rpsManager);

        // 5. Fund RPS Treasury (10% of supply)
        console.log("[5/7] Funding RPS treasury...");
        brrrToken.transfer(rpsManager, rpsAmount);
        console.log("      Sent:", rpsAmount / 1e18, "BRRR (10%)");

        // 6. Timelock
        console.log("[6/7] Deploying BRRRTimelock...");
        address[] memory proposers = new address[](0);
        address[] memory executors = new address[](1);
        executors[0] = address(0); // Anyone can execute
        
        BRRRTimelock timelockContract = new BRRRTimelock(
            timelockDelay,
            proposers,
            executors,
            deployer
        );
        timelock = address(timelockContract);
        console.log("      BRRRTimelock:", timelock);
        console.log("      Delay:", timelockDelay, "seconds");

        // 7. Governor
        console.log("[7/7] Deploying BRRRGovernor...");
        BRRRGovernor governorContract = new BRRRGovernor(
            IVotes(brrr),
            timelockContract,
            votingDelay,
            votingPeriod,
            proposalThreshold,
            quorumPercent
        );
        governor = address(governorContract);
        console.log("      BRRRGovernor:", governor);

        // ===========================================
        // CONFIGURE PERMISSIONS
        // ===========================================
        console.log("");
        console.log("Configuring permissions...");
        
        // Timelock roles for Governor
        timelockContract.grantRole(timelockContract.PROPOSER_ROLE(), governor);
        timelockContract.grantRole(timelockContract.CANCELLER_ROLE(), governor);
        console.log("  - Governor granted PROPOSER + CANCELLER roles");
        
        // Reward distributors on StakingRewards
        stakingRewards.setRewardsDistributorUSDC(raffleManager);
        stakingRewards.setRewardsDistributorBRRR(rpsManager);
        console.log("  - RaffleManager set as USDC distributor");
        console.log("  - RpsManager set as BRRR distributor");

        vm.stopBroadcast();

        _printPostDeployment(deployer, timelockDelay);
    }

    function _printPostDeployment(address, uint256) internal view {
        console.log("");
        console.log("==========================================");
        console.log("          DEPLOYMENT COMPLETE             ");
        console.log("==========================================");
        console.log("");
        console.log("CONTRACT ADDRESSES:");
        console.log("-------------------------------------------");
        console.log("BRRR:          ", brrr);
        console.log("USDC:          ", usdc);
        console.log("StakingRewards:", staking);
        console.log("RaffleManager: ", raffleManager);
        console.log("RpsManager:    ", rpsManager);
        console.log("VRF Adapter:   ", rng);
        console.log("Timelock:      ", timelock);
        console.log("Governor:      ", governor);
        console.log("");
        
        console.log("==========================================");
        console.log("   NEXT STEPS                             ");
        console.log("==========================================");
        console.log("");
        console.log("1. DEPLOY GAS PREDICTION MARKET");
        console.log("   Set these in gas-prediction-protocol/.env:");
        console.log(string.concat("   USDC_ADDRESS=", vm.toString(usdc)));
        console.log(string.concat("   STAKING_ADDRESS=", vm.toString(staking)));
        console.log("");
        console.log("   Then whitelist it:");
        console.log(string.concat("   cast send ", vm.toString(staking), " \"setUSDCDistributor(address,bool)\" <GAS_MARKET> true --account brrr-deployer --rpc-url <RPC>"));
        console.log("");
        
        console.log("2. SETUP CHAINLINK AUTOMATION");
        console.log("   Register upkeeps at https://automation.chain.link");
        console.log("   - StakingRewards (rollEpochIfReady)");
        console.log("   - RaffleManager (performUpkeep)");
        console.log("   - RpsManager (performUpkeep)");
        console.log("   - GasPredictionMarket (performUpkeep)");
        console.log("");
        console.log("   Then set forwarders:");
        console.log(string.concat("   cast send ", vm.toString(staking), " \"setAutomationForwarder(address)\" <FORWARDER> --account brrr-deployer --rpc-url <RPC>"));
        console.log(string.concat("   cast send ", vm.toString(raffleManager), " \"setAutomationForwarder(address)\" <FORWARDER> --account brrr-deployer --rpc-url <RPC>"));
        console.log(string.concat("   cast send ", vm.toString(rpsManager), " \"setAutomationForwarder(address)\" <FORWARDER> --account brrr-deployer --rpc-url <RPC>"));
        console.log("");
        
        console.log("3. ADD LIQUIDITY (optional)");
        console.log("   WETH:", WETH);
        console.log("   BRRR:", brrr);
        console.log("");
        
        console.log("4. TRANSFER OWNERSHIP TO DAO");
        console.log("   After everything is configured and tested:");
        console.log("   forge script script/TransferOwnershipToDAO.s.sol --account brrr-deployer --broadcast");
        console.log("");
        
        console.log("==========================================");
        console.log("   FRONTEND .env                          ");
        console.log("==========================================");
        console.log("");
        console.log(string.concat("NEXT_PUBLIC_CHAIN_ID=", vm.toString(block.chainid)));
        console.log(string.concat("NEXT_PUBLIC_USDC=", vm.toString(usdc)));
        console.log(string.concat("NEXT_PUBLIC_BRRR=", vm.toString(brrr)));
        console.log(string.concat("NEXT_PUBLIC_STAKING=", vm.toString(staking)));
        console.log(string.concat("NEXT_PUBLIC_VRF_ADAPTER=", vm.toString(rng)));
        console.log(string.concat("NEXT_PUBLIC_MANAGER=", vm.toString(raffleManager)));
        console.log(string.concat("NEXT_PUBLIC_RPS=", vm.toString(rpsManager)));
        console.log(string.concat("NEXT_PUBLIC_TIMELOCK=", vm.toString(timelock)));
        console.log(string.concat("NEXT_PUBLIC_GOVERNOR=", vm.toString(governor)));
        console.log("NEXT_PUBLIC_GAS_PREDICTION_MARKET=<ADDRESS>");
        console.log("");
    }
}
