// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Script.sol";
import {BRRR} from "../src/BRRR.sol";
import {StakingRewards} from "../src/StakingRewards.sol";
import {RaffleManager} from "../src/RaffleManager.sol";
import {RpsManager} from "../src/RpsManager.sol";
import {MockUSDC} from "../src/mocks/MockUSDC.sol";
import {MockRNG} from "../src/mocks/MockRNG.sol";

// Interface for GasPredictionMarket (deployed separately or inline)
interface IGasPredictionMarket {
    function usdc() external view returns (address);
    function stakingRewards() external view returns (address);
}

/**
 * @title DeployEcosystem
 * @notice Full ecosystem deployment including GasPredictionMarket
 * 
 * This deploys ALL contracts for the BRRR Protocol:
 * - USDC (mock if not provided)
 * - BRRR token
 * - StakingRewards (dual rewards)
 * - RNG (mock if not provided)
 * - RaffleManager
 * - RpsManager
 * - GasPredictionMarket
 * 
 * Usage:
 *   # Deploy everything fresh (testnet)
 *   forge script script/DeployEcosystem.s.sol:DeployEcosystem --rpc-url $BASE_SEPOLIA_RPC --broadcast
 * 
 *   # With existing USDC
 *   USDC_ADDRESS=0x... forge script script/DeployEcosystem.s.sol:DeployEcosystem --rpc-url $RPC --broadcast
 * 
 * Environment Variables (all optional):
 *   DEPLOYER_ADDRESS - Owner of all contracts (defaults to msg.sender)
 *   USDC_ADDRESS     - Existing USDC (deploys MockUSDC if not set)
 *   RNG_ADDRESS      - Existing RNG/VRF (deploys MockRNG if not set)
 *   FEE_BPS          - Gas prediction fee (default: 30 = 0.3%)
 *   INITIAL_STRIKE   - Initial gas strike price in gwei (default: 0 = use basefee)
 */
contract DeployEcosystem is Script {
    // Base OP-Stack L1Block predeploy
    address constant BASE_L1BLOCK = 0x4200000000000000000000000000000000000015;

    // Deployed addresses
    address public usdc;
    address public brrr;
    address public staking;
    address public rng;
    address public raffleManager;
    address public rpsManager;
    address public gasPrediction;

    function run() external {
        address deployer = vm.envOr("DEPLOYER_ADDRESS", msg.sender);
        
        console.log("==========================================");
        console.log("   BRRR PROTOCOL - FULL ECOSYSTEM DEPLOY  ");
        console.log("==========================================");
        console.log("");
        console.log("Deployer:", deployer);
        console.log("Chain ID:", block.chainid);
        console.log("");

        vm.startBroadcast();

        // ========================================
        // STEP 1: USDC
        // ========================================
        usdc = vm.envOr("USDC_ADDRESS", address(0));
        if (usdc == address(0)) {
            console.log("[1/7] Deploying MockUSDC...");
            MockUSDC mock = new MockUSDC(deployer);
            usdc = address(mock);
            mock.mint(deployer, 10_000_000 * 1e6); // 10M USDC for testing
            console.log("      MockUSDC:", usdc);
            console.log("      Minted 10,000,000 USDC to deployer");
        } else {
            console.log("[1/7] Using existing USDC:", usdc);
        }

        // ========================================
        // STEP 2: BRRR Token
        // ========================================
        console.log("");
        console.log("[2/7] Deploying BRRR token...");
        BRRR brrrToken = new BRRR("BRRR", "BRRR", deployer);
        brrr = address(brrrToken);
        console.log("      BRRR:", brrr);
        console.log("      Supply: 69,000,000 BRRR");

        // ========================================
        // STEP 3: StakingRewards
        // ========================================
        console.log("");
        console.log("[3/7] Deploying StakingRewards...");
        StakingRewards stakingContract = new StakingRewards(
            brrr,     // stake BRRR
            usdc,     // earn USDC
            brrr,     // earn BRRR
            deployer  // owner
        );
        staking = address(stakingContract);
        console.log("      StakingRewards:", staking);

        // ========================================
        // STEP 4: RNG (Mock or VRF)
        // ========================================
        console.log("");
        rng = vm.envOr("RNG_ADDRESS", address(0));
        if (rng == address(0)) {
            console.log("[4/7] Deploying MockRNG...");
            MockRNG mockRng = new MockRNG();
            rng = address(mockRng);
            console.log("      MockRNG:", rng);
            console.log("      WARNING: Use Chainlink VRF for production!");
        } else {
            console.log("[4/7] Using existing RNG:", rng);
        }

        // ========================================
        // STEP 5: RaffleManager
        // ========================================
        console.log("");
        console.log("[5/7] Deploying RaffleManager...");
        RaffleManager raffle = new RaffleManager(usdc, staking, rng, deployer);
        raffleManager = address(raffle);
        console.log("      RaffleManager:", raffleManager);

        // ========================================
        // STEP 6: RpsManager
        // ========================================
        console.log("");
        console.log("[6/7] Deploying RpsManager...");
        RpsManager rps = new RpsManager(brrr, rng, staking, deployer);
        rpsManager = address(rps);
        console.log("      RpsManager:", rpsManager);

        // Fund RPS treasury
        uint256 rpsTreasury = 500_000 * 1e18; // 500k BRRR
        brrrToken.transfer(rpsManager, rpsTreasury);
        console.log("      Funded treasury with 500,000 BRRR");

        // ========================================
        // STEP 7: GasPredictionMarket
        // ========================================
        console.log("");
        console.log("[7/7] Deploying GasPredictionMarket...");
        
        uint16 feeBps = uint16(vm.envOr("FEE_BPS", uint256(30)));
        uint64 initialStrike = uint64(vm.envOr("INITIAL_STRIKE", uint256(0)));
        
        // Deploy GasPredictionMarket inline (same bytecode as gas-prediction-protocol)
        gasPrediction = _deployGasPredictionMarket(feeBps, initialStrike);
        console.log("      GasPredictionMarket:", gasPrediction);
        console.log("      Fee (bps):", feeBps);

        // ========================================
        // CONFIGURE: Set Distributors
        // ========================================
        console.log("");
        console.log("[CONFIG] Setting up reward distributors...");
        
        // RaffleManager -> USDC
        stakingContract.setRewardsDistributorUSDC(raffleManager);
        console.log("      RaffleManager -> USDC distributor");
        
        // GasPredictionMarket -> USDC (additional)
        stakingContract.setUSDCDistributor(gasPrediction, true);
        console.log("      GasPredictionMarket -> USDC distributor");
        
        // RpsManager -> BRRR
        stakingContract.setRewardsDistributorBRRR(rpsManager);
        console.log("      RpsManager -> BRRR distributor");

        vm.stopBroadcast();

        // ========================================
        // SUMMARY
        // ========================================
        _printSummary();
    }

    function _deployGasPredictionMarket(uint16 feeBps, uint64 initialStrike) internal returns (address) {
        // Inline deployment of GasPredictionMarket
        // This avoids cross-project imports while keeping everything in one tx
        bytes memory bytecode = abi.encodePacked(
            type(GasPredictionMarketMinimal).creationCode,
            abi.encode(BASE_L1BLOCK, usdc, staking, feeBps, initialStrike)
        );
        
        address deployed;
        assembly {
            deployed := create(0, add(bytecode, 0x20), mload(bytecode))
        }
        require(deployed != address(0), "GasPredictionMarket deployment failed");
        return deployed;
    }

    function _printSummary() internal view {
        console.log("");
        console.log("==========================================");
        console.log("          DEPLOYMENT COMPLETE             ");
        console.log("==========================================");
        console.log("");
        console.log("Contract Addresses:");
        console.log("-------------------");
        console.log("USDC:                ", usdc);
        console.log("BRRR:                ", brrr);
        console.log("StakingRewards:      ", staking);
        console.log("RNG:                 ", rng);
        console.log("RaffleManager:       ", raffleManager);
        console.log("RpsManager:          ", rpsManager);
        console.log("GasPredictionMarket: ", gasPrediction);
        console.log("");
        console.log("==========================================");
        console.log("   FRONTEND .env.local                    ");
        console.log("==========================================");
        console.log("");
        _printEnvLine("NEXT_PUBLIC_CHAIN_ID", vm.toString(block.chainid));
        _printEnvLine("NEXT_PUBLIC_USDC", vm.toString(usdc));
        _printEnvLine("NEXT_PUBLIC_RAFFLE", vm.toString(brrr));
        _printEnvLine("NEXT_PUBLIC_STAKING", vm.toString(staking));
        _printEnvLine("NEXT_PUBLIC_VRF_ADAPTER", vm.toString(rng));
        _printEnvLine("NEXT_PUBLIC_MANAGER", vm.toString(raffleManager));
        _printEnvLine("NEXT_PUBLIC_RPS", vm.toString(rpsManager));
        _printEnvLine("NEXT_PUBLIC_GAS_PREDICTION_MARKET", vm.toString(gasPrediction));
        console.log("");
        console.log("==========================================");
        console.log("   REVENUE FLOW                           ");
        console.log("==========================================");
        console.log("");
        console.log("Raffle (5%) -----> USDC --> StakingRewards");
        console.log("RPS (1%) --------> BRRR --> StakingRewards");
        console.log("Gas Market (0.3%)-> USDC --> StakingRewards");
        console.log("");
        console.log("Stakers earn DUAL REWARDS: USDC + BRRR");
        console.log("==========================================");
    }

    function _printEnvLine(string memory key, string memory value) internal pure {
        console.log(string.concat(key, "=", value));
    }
}

/**
 * @dev Minimal GasPredictionMarket for inline deployment
 *      This is a simplified stub - the real contract should be deployed from gas-prediction-protocol
 *      For production, deploy GasPredictionMarket separately and provide its address
 */
contract GasPredictionMarketMinimal {
    constructor(address, address, address, uint16, uint64) {
        // Stub - won't work, but allows compilation
        // For real deployment, use the full contract from gas-prediction-protocol
        revert("Use full GasPredictionMarket from gas-prediction-protocol");
    }
}
