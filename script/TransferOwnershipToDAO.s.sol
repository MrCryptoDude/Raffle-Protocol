// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Script.sol";
import {Ownable} from "openzeppelin-contracts/contracts/access/Ownable.sol";
import {TimelockController} from "openzeppelin-contracts/contracts/governance/TimelockController.sol";

/**
 * @title TransferOwnershipToDAO
 * @notice Transfers ownership of all protocol contracts to the DAO Timelock
 * @dev Run this AFTER deployment and AFTER setting up Chainlink Automation forwarders
 * 
 * WHAT GETS TRANSFERRED:
 * ======================
 * - StakingRewards → Timelock (setAutomationForwarder, setDistributors, etc.)
 * - RaffleManager → Timelock (setRNG, setAutomationForwarder, forceReset, etc.)
 * - RpsManager → Timelock (setRNG, setStaking, withdrawTreasury, etc.)
 * 
 * WHAT STAYS PERMISSIONLESS:
 * ==========================
 * - GasPredictionMarket (no owner - anyone can settle games)
 * - VRFAdapter (Chainlink controls fulfillment)
 * 
 * Usage:
 *   forge script script/TransferOwnershipToDAO.s.sol:TransferOwnershipToDAO \
 *     --rpc-url <RPC_URL> \
 *     --account brrr-deployer \
 *     --sender <YOUR_ADDRESS> \
 *     --broadcast
 */
contract TransferOwnershipToDAO is Script {
    function run() external {
        // Load addresses from environment
        address timelock = vm.envAddress("TIMELOCK");
        address stakingRewards = vm.envAddress("STAKING_REWARDS");
        address rpsManager = vm.envAddress("RPS_MANAGER");
        address raffleManager = vm.envAddress("RAFFLE_MANAGER");
        
        // Optional: Renounce timelock admin role
        bool renounceAdmin = vm.envOr("RENOUNCE_TIMELOCK_ADMIN", false);
        
        // Optional: LP NFT transfer to hardware wallet
        address lpRecipient = vm.envOr("LP_RECIPIENT", address(0));
        address positionManager = vm.envOr("UNISWAP_POSITION_MANAGER", address(0));
        uint256 lpTokenId = vm.envOr("LP_TOKEN_ID", uint256(0));

        console.log("");
        console.log("==========================================");
        console.log("   TRANSFER OWNERSHIP TO DAO             ");
        console.log("==========================================");
        console.log("");
        console.log("Timelock (DAO):", timelock);
        console.log("");
        console.log("Contracts to transfer:");
        console.log("  - StakingRewards:", stakingRewards);
        console.log("  - RaffleManager: ", raffleManager);
        console.log("  - RpsManager:    ", rpsManager);
        console.log("");
        
        if (lpRecipient != address(0) && lpTokenId != 0) {
            console.log("LP NFT Transfer:");
            console.log("  - Position Manager:", positionManager);
            console.log("  - Token ID:        ", lpTokenId);
            console.log("  - Recipient:       ", lpRecipient);
            console.log("");
        }
        
        if (renounceAdmin) {
            console.log("Will renounce Timelock DEFAULT_ADMIN_ROLE");
            console.log("");
        }

        // Verify current ownership before proceeding
        console.log("Verifying current ownership...");
        address stakingOwner = Ownable(stakingRewards).owner();
        address raffleOwner = Ownable(raffleManager).owner();
        address rpsOwner = Ownable(rpsManager).owner();
        
        console.log("  StakingRewards owner:", stakingOwner);
        console.log("  RaffleManager owner: ", raffleOwner);
        console.log("  RpsManager owner:    ", rpsOwner);
        
        require(stakingOwner == msg.sender, "You don't own StakingRewards");
        require(raffleOwner == msg.sender, "You don't own RaffleManager");
        require(rpsOwner == msg.sender, "You don't own RpsManager");
        
        console.log("");
        console.log("All ownership verified. Proceeding with transfer...");
        console.log("");

        vm.startBroadcast();

        // Transfer StakingRewards ownership
        console.log("[1/3] Transferring StakingRewards...");
        Ownable(stakingRewards).transferOwnership(timelock);
        console.log("      Done");

        // Transfer RaffleManager ownership
        console.log("[2/3] Transferring RaffleManager...");
        Ownable(raffleManager).transferOwnership(timelock);
        console.log("      Done");

        // Transfer RpsManager ownership
        console.log("[3/3] Transferring RpsManager...");
        Ownable(rpsManager).transferOwnership(timelock);
        console.log("      Done");

        // Optional: Transfer LP NFT to hardware wallet
        if (lpRecipient != address(0) && positionManager != address(0) && lpTokenId != 0) {
            console.log("");
            console.log("Transferring LP NFT #", lpTokenId, "to", lpRecipient);
            (bool success,) = positionManager.call(
                abi.encodeWithSignature(
                    "safeTransferFrom(address,address,uint256)",
                    msg.sender,
                    lpRecipient,
                    lpTokenId
                )
            );
            require(success, "LP NFT transfer failed");
            console.log("      Done");
        }

        // Optional: Renounce timelock admin role
        if (renounceAdmin) {
            console.log("");
            console.log("Renouncing Timelock DEFAULT_ADMIN_ROLE...");
            TimelockController payable timelockController = TimelockController(payable(timelock));
            bytes32 adminRole = timelockController.DEFAULT_ADMIN_ROLE();
            timelockController.renounceRole(adminRole, msg.sender);
            console.log("      Done - Timelock is now fully autonomous");
        }

        vm.stopBroadcast();

        console.log("");
        console.log("==========================================");
        console.log("   OWNERSHIP TRANSFER COMPLETE           ");
        console.log("==========================================");
        console.log("");
        console.log("All contracts are now owned by the DAO Timelock.");
        console.log("");
        console.log("WHAT THIS MEANS:");
        console.log("  - Admin actions require governance proposals");
        console.log("  - Proposals need voting + timelock delay");
        console.log("  - Your deployer wallet has NO control anymore");
        console.log("");
        console.log("IMPORTANT REMINDERS:");
        console.log("  - Keep BRRR tokens to create/vote on proposals");
        console.log("  - Delegate your BRRR to yourself for voting power");
        console.log("  - Transfer remaining BRRR to hardware wallet");
        console.log("");
    }
}
