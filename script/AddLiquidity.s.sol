// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Script.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";

interface INonfungiblePositionManager {
    struct MintParams {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }

    function mint(MintParams calldata params)
        external
        payable
        returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);

    function createAndInitializePoolIfNecessary(
        address token0,
        address token1,
        uint24 fee,
        uint160 sqrtPriceX96
    ) external payable returns (address pool);
}

interface IWETH {
    function deposit() external payable;
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/**
 * @title AddLiquidity
 * @notice Creates WETH/BRRR pool and adds liquidity on Uniswap V3
 * 
 * Works on both Base Sepolia (testnet) and Base Mainnet.
 * YOU own the LP position and collect the fees.
 * 
 * Usage:
 *   # Testnet
 *   BRRR=0x... forge script script/AddLiquidity.s.sol:AddLiquidity --rpc-url $RPC --broadcast
 *   
 *   # Mainnet
 *   BRRR=0x... forge script script/AddLiquidity.s.sol:AddLiquidity --rpc-url $BASE_RPC --broadcast
 * 
 * Environment:
 *   BRRR        - BRRR token address (required)
 *   WETH_AMOUNT - Amount of WETH in wei (default: 0.05 ETH)
 *   BRRR_AMOUNT - Amount of BRRR in wei (default: 1M BRRR)
 */
contract AddLiquidity is Script {
    // Same WETH on both Base Mainnet and Sepolia
    address constant WETH = 0x4200000000000000000000000000000000000006;
    
    // Uniswap V3 Position Managers
    address constant POSITION_MANAGER_MAINNET = 0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1;
    address constant POSITION_MANAGER_SEPOLIA = 0x27F971cb582BF9E50F397e4d29a5C7A34f11faA2;
    
    // Pool config
    uint24 constant FEE = 3000; // 0.3%
    
    // Full range ticks for 0.3% fee (tick spacing = 60)
    int24 constant TICK_LOWER = -887220;
    int24 constant TICK_UPPER = 887220;

    function run() external {
        address deployer = msg.sender;
        
        // Get BRRR address
        address brrr = vm.envAddress("BRRR");
        
        // Amounts
        uint256 wethAmount = vm.envOr("WETH_AMOUNT", uint256(0.05 ether));
        uint256 brrrAmount = vm.envOr("BRRR_AMOUNT", uint256(1_000_000 * 1e18));
        
        // Select position manager based on chain
        address positionManager = block.chainid == 8453 
            ? POSITION_MANAGER_MAINNET 
            : POSITION_MANAGER_SEPOLIA;
        
        console.log("==========================================");
        console.log("   ADD WETH/BRRR LIQUIDITY                ");
        console.log("==========================================");
        console.log("");
        console.log("Network:", block.chainid == 8453 ? "BASE MAINNET" : "BASE SEPOLIA");
        console.log("Deployer:", deployer);
        console.log("Position Manager:", positionManager);
        console.log("");
        console.log("WETH:", WETH);
        console.log("BRRR:", brrr);
        console.log("WETH Amount:", wethAmount);
        console.log("BRRR Amount:", brrrAmount);
        console.log("");

        // Sort tokens (Uniswap requires token0 < token1)
        address token0;
        address token1;
        uint256 amount0;
        uint256 amount1;
        
        if (WETH < brrr) {
            token0 = WETH;
            token1 = brrr;
            amount0 = wethAmount;
            amount1 = brrrAmount;
        } else {
            token0 = brrr;
            token1 = WETH;
            amount0 = brrrAmount;
            amount1 = wethAmount;
        }
        
        console.log("Token0:", token0);
        console.log("Token1:", token1);
        console.log("");

        vm.startBroadcast();

        // Calculate sqrtPriceX96 based on token ordering
        uint160 sqrtPriceX96;
        if (WETH < brrr) {
            // WETH is token0, price = BRRR/WETH = 20M BRRR per WETH
            sqrtPriceX96 = 354067916206649929684052787200000;
        } else {
            // BRRR is token0, price = WETH/BRRR
            sqrtPriceX96 = 17731978812593;
        }
        
        console.log("Creating pool...");
        address pool = INonfungiblePositionManager(positionManager)
            .createAndInitializePoolIfNecessary(token0, token1, FEE, sqrtPriceX96);
        console.log("Pool:", pool);

        // Approve tokens
        console.log("Approving tokens...");
        IERC20(token0).approve(positionManager, amount0);
        IERC20(token1).approve(positionManager, amount1);

        // Mint LP position
        console.log("Minting LP position...");
        INonfungiblePositionManager.MintParams memory params = INonfungiblePositionManager.MintParams({
            token0: token0,
            token1: token1,
            fee: FEE,
            tickLower: TICK_LOWER,
            tickUpper: TICK_UPPER,
            amount0Desired: amount0,
            amount1Desired: amount1,
            amount0Min: 0,
            amount1Min: 0,
            recipient: deployer,  // YOU receive the NFT position
            deadline: block.timestamp + 3600
        });

        (uint256 tokenId, uint128 liquidity, uint256 used0, uint256 used1) = 
            INonfungiblePositionManager(positionManager).mint(params);

        vm.stopBroadcast();

        console.log("");
        console.log("==========================================");
        console.log("   LP CREATED - YOU OWN IT!               ");
        console.log("==========================================");
        console.log("");
        console.log("Pool:", pool);
        console.log("NFT Token ID:", tokenId);
        console.log("Liquidity:", liquidity);
        console.log("Token0 Used:", used0);
        console.log("Token1 Used:", used1);
        console.log("");
        console.log("The LP NFT is in YOUR wallet.");
        console.log("YOU collect all trading fees.");
        console.log("");
    }
}
