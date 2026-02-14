// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Script.sol";
import {VRFAdapter} from "../src/rng/VRFAdapter.sol";

/**
 * @title DeployVRFAdapter
 * @notice Deploy VRFAdapter for Chainlink VRF v2.5
 * 
 * Base Mainnet:
 *   VRF_COORDINATOR=0xd5D517aBE5cF79B7e95eC98dB0f0277788aFF634
 *   KEY_HASH=0x00b81b5a9a1fd705bd82de4d8296a82b39f00dc1f3a229e59166a79bba59de7f
 *   
 * Base Sepolia:
 *   VRF_COORDINATOR=0x5C210eF41CD1a72de73bF76eC39637bB0d3d7BEE
 *   KEY_HASH=0x9e9e46732b32662b9adc6f3abdf6c5e926a666d174a4d6b8e39c4cca76a38897
 *
 * Usage:
 *   forge script script/DeployVRFAdapter.s.sol:DeployVRFAdapter \
 *     --rpc-url https://mainnet.base.org \
 *     --account brrr-deployer \
 *     --sender 0xb118AcCA8A28CeaD3844e5f17C460561BaF0D14d \
 *     --broadcast
 */
contract DeployVRFAdapter is Script {
    // Base Mainnet
    address constant MAINNET_COORDINATOR = 0xd5D517aBE5cF79B7e95eC98dB0f0277788aFF634;
    bytes32 constant MAINNET_KEY_HASH = 0x00b81b5a9a1fd705bd82de4d8296a82b39f00dc1f3a229e59166a79bba59de7f;
    
    // Base Sepolia
    address constant SEPOLIA_COORDINATOR = 0x5C210eF41CD1a72de73bF76eC39637bB0d3d7BEE;
    bytes32 constant SEPOLIA_KEY_HASH = 0x9e9e46732b32662b9adc6f3abdf6c5e926a666d174a4d6b8e39c4cca76a38897;

    function run() external {
        // Load subscription ID from env
        uint256 subId = vm.envUint("VRF_SUB_ID");
        require(subId != 0, "VRF_SUB_ID required");

        // Select network params
        address coordinator;
        bytes32 keyHash;
        
        if (block.chainid == 8453) {
            // Base Mainnet
            coordinator = MAINNET_COORDINATOR;
            keyHash = MAINNET_KEY_HASH;
            console.log("Network: Base Mainnet");
        } else if (block.chainid == 84532) {
            // Base Sepolia
            coordinator = SEPOLIA_COORDINATOR;
            keyHash = SEPOLIA_KEY_HASH;
            console.log("Network: Base Sepolia");
        } else {
            revert("Unsupported chain");
        }

        // Config
        uint32 callbackGasLimit = 100_000;  // Enough for storing 1 word
        uint16 requestConfirmations = 3;     // Standard for Base

        console.log("==========================================");
        console.log("     CHAINLINK VRF ADAPTER DEPLOYMENT     ");
        console.log("==========================================");
        console.log("");
        console.log("VRF Coordinator:", coordinator);
        console.log("Key Hash:", vm.toString(keyHash));
        console.log("Subscription ID:", subId);
        console.log("Callback Gas Limit:", callbackGasLimit);
        console.log("Request Confirmations:", requestConfirmations);
        console.log("");

        vm.startBroadcast();

        VRFAdapter adapter = new VRFAdapter(
            coordinator,
            subId,
            keyHash,
            callbackGasLimit,
            requestConfirmations
        );

        vm.stopBroadcast();

        console.log("==========================================");
        console.log("          DEPLOYMENT COMPLETE             ");
        console.log("==========================================");
        console.log("");
        console.log("VRFAdapter:", address(adapter));
        console.log("");
        console.log("NEXT STEPS:");
        console.log("1. Add VRFAdapter as consumer on your VRF subscription:");
        console.log("   - Go to https://vrf.chain.link");
        console.log("   - Select subscription", subId);
        console.log("   - Add consumer:", address(adapter));
        console.log("");
        console.log("2. Set RNG_ADDRESS in your .env:");
        console.log(string.concat("   RNG_ADDRESS=", vm.toString(address(adapter))));
        console.log("");
    }
}
