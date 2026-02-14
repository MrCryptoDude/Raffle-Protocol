// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import {RaffleManager} from "../src/RaffleManager.sol";
import {RpsManager} from "../src/RpsManager.sol";
import {StakingRewards} from "../src/StakingRewards.sol";
import {BRRR} from "../src/BRRR.sol";
import {MockUSDC} from "../src/mocks/MockUSDC.sol";
import {MockRNG} from "../src/mocks/MockRNG.sol";

/**
 * @title Integration Test Suite
 * @notice Tests full protocol flows: Raffle → Staking, RPS → Staking, multi-user scenarios
 */
contract IntegrationTest is Test {
    // Contracts
    RaffleManager public raffle;
    RpsManager public rps;
    StakingRewards public staking;
    BRRR public brrr;
    MockUSDC public usdc;
    MockRNG public mockRng;

    // Actors
    address public governance = address(0x1111);
    address public alice = address(0x2222); // Raffle player
    address public bob = address(0x3333);   // RPS player
    address public charlie = address(0x4444); // Staker
    address public dave = address(0x5555);    // Staker

    // Constants
    uint256 constant USDC_AMOUNT = 10_000 * 1e6; // $10k
    uint256 constant BRRR_AMOUNT = 100_000e18;   // 100k BRRR
    uint256 constant TICKET_PRICE = 10 * 1e6;   // $10
    uint256 constant RAFFLE_TARGET = 1000 * 1e6; // $1000 pot

    function setUp() public {
        // Deploy tokens
        usdc = new MockUSDC(address(this));
        brrr = new BRRR("BRRR", "BRRR", address(this));

        // Deploy staking
        staking = new StakingRewards(
            address(brrr),
            address(usdc),
            address(brrr),
            governance
        );

        // Deploy mock RNG
        mockRng = new MockRNG();

        // Deploy RaffleManager
        raffle = new RaffleManager(
            address(usdc),
            address(staking),
            address(mockRng),
            governance
        );

        // Deploy RpsManager
        rps = new RpsManager(
            address(brrr),
            address(mockRng),
            address(staking),
            governance
        );

        // Authorize distributors
        vm.startPrank(governance);
        staking.setUSDCDistributor(address(raffle), true);
        staking.setBRRRDistributor(address(rps), true);
        vm.stopPrank();

        // Fund users
        usdc.mint(alice, USDC_AMOUNT);
        brrr.transfer(bob, BRRR_AMOUNT);
        brrr.transfer(charlie, BRRR_AMOUNT);
        brrr.transfer(dave, BRRR_AMOUNT);

        // Fund RPS house
        brrr.transfer(address(rps), 1_000_000e18); // 1M BRRR house treasury

        // Approve contracts
        vm.prank(alice);
        usdc.approve(address(raffle), type(uint256).max);
        
        vm.prank(bob);
        brrr.approve(address(rps), type(uint256).max);
        
        vm.prank(charlie);
        brrr.approve(address(staking), type(uint256).max);
        
        vm.prank(dave);
        brrr.approve(address(staking), type(uint256).max);
    }

    // ========================================
    // RAFFLE → STAKING FLOW
    // ========================================

    function testRaffleFlow_StakersEarnUSDC() public {
        // 1. Charlie and Dave stake BRRR
        vm.prank(charlie);
        staking.stake(10_000e18);
        
        vm.prank(dave);
        staking.stake(10_000e18);

        uint256 stakingUsdcBefore = usdc.balanceOf(address(staking));

        // 2. Alice plays raffle (buys all 100 tickets to complete round)
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        // 3. Fulfill VRF and reveal
        uint256 requestId = mockRng.nextRequestId() - 1;
        mockRng.fulfill(address(raffle), requestId, 12345);
        
        vm.prank(alice);
        raffle.reveal(uint8(RaffleManager.RaffleType.Small));

        // 4. Staking should have received 5% of pot ($50)
        uint256 stakingUsdcAfter = usdc.balanceOf(address(staking));
        uint256 expectedStakersCut = RAFFLE_TARGET * 500 / 10000; // 5%
        
        assertEq(
            stakingUsdcAfter - stakingUsdcBefore,
            expectedStakersCut,
            "Staking should receive 5% of raffle pot"
        );

        // 5. Fast forward to end of epoch
        uint256 epochEnd = staking.epochEndsAtUSDC();
        vm.warp(epochEnd + 1);

        // 6. Stakers should have earned USDC rewards
        uint256 charlieEarned = staking.earnedUSDC(charlie);
        uint256 daveEarned = staking.earnedUSDC(dave);

        // Both staked equally, should earn ~50% each
        assertApproxEqAbs(
            charlieEarned,
            expectedStakersCut / 2,
            1e6,
            "Charlie earned ~50% of USDC rewards"
        );
        assertApproxEqAbs(
            daveEarned,
            expectedStakersCut / 2,
            1e6,
            "Dave earned ~50% of USDC rewards"
        );

        // 7. Stakers claim rewards
        uint256 charlieUsdcBefore = usdc.balanceOf(charlie);
        vm.prank(charlie);
        staking.claim();

        assertGt(
            usdc.balanceOf(charlie),
            charlieUsdcBefore,
            "Charlie received USDC rewards"
        );
    }

    // ========================================
    // RPS → STAKING FLOW
    // ========================================

    function testRPSFlow_StakersEarnBRRR() public {
        // 1. Charlie and Dave stake BRRR
        vm.prank(charlie);
        staking.stake(10_000e18);
        
        vm.prank(dave);
        staking.stake(10_000e18);

        uint256 stakingBrrrBefore = brrr.balanceOf(address(staking));

        // 2. Bob plays RPS and loses (house wins)
        uint256 betAmount = 10_000e18;
        
        vm.prank(bob);
        uint256 gameId = rps.play(betAmount, uint8(RpsManager.Move.Rock));

        // 3. Fulfill VRF - House plays Paper (beats Rock)
        uint256 requestId = mockRng.nextRequestId() - 1;
        mockRng.fulfill(address(rps), requestId, 1); // Paper

        // 4. Settle game
        rps.settle(gameId);

        // 5. Staking should have received 1% fee (100 BRRR)
        uint256 stakingBrrrAfter = brrr.balanceOf(address(staking));
        uint256 expectedFee = betAmount / 100; // 1%
        
        assertEq(
            stakingBrrrAfter - stakingBrrrBefore,
            expectedFee,
            "Staking should receive 1% BRRR fee"
        );

        // 6. Fast forward to end of epoch
        uint256 epochEnd = staking.epochEndsAtBRRR();
        vm.warp(epochEnd + 1);

        // 7. Stakers should have earned BRRR rewards
        uint256 charlieEarned = staking.earnedBRRR(charlie);
        uint256 daveEarned = staking.earnedBRRR(dave);

        // Both staked equally, should earn ~50% each
        assertApproxEqAbs(
            charlieEarned,
            expectedFee / 2,
            1e18,
            "Charlie earned ~50% of BRRR rewards"
        );
        assertApproxEqAbs(
            daveEarned,
            expectedFee / 2,
            1e18,
            "Dave earned ~50% of BRRR rewards"
        );
    }

    // ========================================
    // FULL PROTOCOL INTEGRATION
    // ========================================

    function testFullProtocol_MultipleRevenueSources() public {
        // 1. Stakers join
        vm.prank(charlie);
        staking.stake(10_000e18);
        
        vm.prank(dave);
        staking.stake(10_000e18);

        uint256 stakingUsdcBefore = usdc.balanceOf(address(staking));
        uint256 stakingBrrrBefore = brrr.balanceOf(address(staking));

        // 2. Alice plays raffle
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        uint256 raffleRequestId = mockRng.nextRequestId() - 1;
        mockRng.fulfill(address(raffle), raffleRequestId, 12345);
        
        vm.prank(alice);
        raffle.reveal(uint8(RaffleManager.RaffleType.Small));

        // 3. Bob plays RPS multiple times
        for (uint256 i = 0; i < 5; i++) {
            vm.prank(bob);
            uint256 gameId = rps.play(5_000e18, uint8(RpsManager.Move.Rock));

            uint256 rpsRequestId = mockRng.nextRequestId() - 1;
            mockRng.fulfill(address(rps), rpsRequestId, 1); // House wins
            rps.settle(gameId);
        }

        // 4. Check staking received both USDC and BRRR
        uint256 stakingUsdcAfter = usdc.balanceOf(address(staking));
        uint256 stakingBrrrAfter = brrr.balanceOf(address(staking));

        assertGt(
            stakingUsdcAfter,
            stakingUsdcBefore,
            "Staking received USDC from raffle"
        );
        assertGt(
            stakingBrrrAfter,
            stakingBrrrBefore,
            "Staking received BRRR from RPS"
        );

        // 5. Fast forward to end of both epochs
        uint256 usdcEpochEnd = staking.epochEndsAtUSDC();
        uint256 brrrEpochEnd = staking.epochEndsAtBRRR();
        uint256 maxEpochEnd = usdcEpochEnd > brrrEpochEnd ? usdcEpochEnd : brrrEpochEnd;
        vm.warp(maxEpochEnd + 1);

        // 6. Stakers earned from both sources
        uint256 charlieUsdcEarned = staking.earnedUSDC(charlie);
        uint256 charlieBrrrEarned = staking.earnedBRRR(charlie);

        assertGt(charlieUsdcEarned, 0, "Charlie earned USDC");
        assertGt(charlieBrrrEarned, 0, "Charlie earned BRRR");

        // 7. Stakers claim all rewards
        uint256 charlieUsdcBefore = usdc.balanceOf(charlie);
        uint256 charlieBrrrBefore = brrr.balanceOf(charlie);

        vm.prank(charlie);
        staking.claim();

        assertGt(usdc.balanceOf(charlie), charlieUsdcBefore, "Charlie received USDC");
        assertGt(brrr.balanceOf(charlie), charlieBrrrBefore, "Charlie received BRRR");
    }

    // ========================================
    // EDGE CASES & TIMING
    // ========================================

    function testStakeAfterRevenueGenerated() public {
        // 1. Generate revenue BEFORE anyone stakes
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        uint256 raffleRequestId = mockRng.nextRequestId() - 1;
        mockRng.fulfill(address(raffle), raffleRequestId, 12345);
        
        vm.prank(alice);
        raffle.reveal(uint8(RaffleManager.RaffleType.Small));

        // 2. NOW Charlie stakes (after revenue already sent)
        vm.prank(charlie);
        staking.stake(10_000e18);

        // 3. Fast forward
        uint256 epochEnd = staking.epochEndsAtUSDC();
        vm.warp(epochEnd + 1);

        // 4. Charlie should still earn rewards (queued rewards activated)
        uint256 charlieEarned = staking.earnedUSDC(charlie);
        assertGt(charlieEarned, 0, "Charlie earned from queued rewards");
    }

    function testMultipleRaffleRounds() public {
        // Stakers join
        vm.prank(charlie);
        staking.stake(10_000e18);

        uint256 charlieUsdcStart = usdc.balanceOf(charlie);

        // Complete 3 raffle rounds
        for (uint256 i = 0; i < 3; i++) {
            vm.prank(alice);
            raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

            uint256 requestId = mockRng.nextRequestId() - 1;
            mockRng.fulfill(address(raffle), requestId, uint256(keccak256(abi.encode(i))));
        
            vm.prank(alice);
            raffle.reveal(uint8(RaffleManager.RaffleType.Small));
        }

        // Fast forward past epoch 1
        uint256 epoch1End = staking.epochEndsAtUSDC();
        vm.warp(epoch1End + 1);

        // Claim epoch 1 rewards (first round's $50)
        vm.prank(charlie);
        staking.claim();

        uint256 charlieUsdcAfterEpoch1 = usdc.balanceOf(charlie);
    
        // Verify Charlie got ~$50 from epoch 1
        uint256 expectedEpoch1 = (RAFFLE_TARGET * 500 / 10000);
        assertApproxEqAbs(
            charlieUsdcAfterEpoch1 - charlieUsdcStart,
            expectedEpoch1,
            1e6,
            "Charlie earned from epoch 1 (first round)"
        );

        // Fast forward past epoch 2
        uint256 epoch2End = staking.epochEndsAtUSDC();
        vm.warp(epoch2End + 1);

        // Claim epoch 2 rewards (rounds 2 & 3 = $100)
        vm.prank(charlie);
        staking.claim();

        uint256 charlieUsdcFinal = usdc.balanceOf(charlie);

        // Verify Charlie now has all 3 rounds worth (~$150 total)
        uint256 expectedTotal = (RAFFLE_TARGET * 500 / 10000) * 3; // $150
        assertApproxEqAbs(
            charlieUsdcFinal - charlieUsdcStart,
            expectedTotal,
            3e6,
            "Charlie earned from all 3 rounds across 2 epochs"
        );
    }

    // ========================================
// ALL RAFFLE TYPES TEST
// ========================================

function testAllRaffleTypes_StakersEarnFromAll() public {
    // Stakers join
    vm.prank(charlie);
    staking.stake(50_000e18);

    // Fund Alice with enough USDC for all raffles
    usdc.mint(alice, 1_200_000 * 1e6);
    vm.prank(alice);
    usdc.approve(address(raffle), type(uint256).max);

    uint256 stakingUsdcBefore = usdc.balanceOf(address(staking));

    // Get the TICKET_PRICE from the contract (all tickets are $10)
    uint256 ticketPrice = 10 * 1e6; // All raffle tickets cost $10

    // 1. Complete SMALL raffle
    (, uint256 smallTarget,,,, ) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Small));
    uint256 smallTicketsNeeded = smallTarget / ticketPrice; // $1,000 / $10 = 100 tickets
    
    vm.prank(alice);
    raffle.deposit(uint8(RaffleManager.RaffleType.Small), uint32(smallTicketsNeeded));

    uint256 smallRequestId = mockRng.nextRequestId() - 1;
    mockRng.fulfill(address(raffle), smallRequestId, 11111);
    vm.prank(alice);
    raffle.reveal(uint8(RaffleManager.RaffleType.Small));

    // 2. Complete MEDIUM raffle
    (, uint256 mediumTarget,,,, ) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Medium));
    uint256 mediumTicketsNeeded = mediumTarget / ticketPrice; // $10,000 / $10 = 1,000 tickets
    
    vm.prank(alice);
    raffle.deposit(uint8(RaffleManager.RaffleType.Medium), uint32(mediumTicketsNeeded));

    uint256 mediumRequestId = mockRng.nextRequestId() - 1;
    mockRng.fulfill(address(raffle), mediumRequestId, 22222);
    vm.prank(alice);
    raffle.reveal(uint8(RaffleManager.RaffleType.Medium));

    // 3. Complete LARGE raffle
    (, uint256 largeTarget,,,, ) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Large));
    uint256 largeTicketsNeeded = largeTarget / ticketPrice; // $100,000 / $10 = 10,000 tickets
    
    vm.prank(alice);
    raffle.deposit(uint8(RaffleManager.RaffleType.Large), uint32(largeTicketsNeeded));

    uint256 largeRequestId = mockRng.nextRequestId() - 1;
    mockRng.fulfill(address(raffle), largeRequestId, 33333);
    vm.prank(alice);
    raffle.reveal(uint8(RaffleManager.RaffleType.Large));

    // 4. Complete MEGA raffle
    (, uint256 megaTarget,,,, ) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Mega));
    uint256 megaTicketsNeeded = megaTarget / ticketPrice; // $1,000,000 / $10 = 100,000 tickets
    
    vm.prank(alice);
    raffle.deposit(uint8(RaffleManager.RaffleType.Mega), uint32(megaTicketsNeeded));

    uint256 megaRequestId = mockRng.nextRequestId() - 1;
    mockRng.fulfill(address(raffle), megaRequestId, 44444);
    vm.prank(alice);
    raffle.reveal(uint8(RaffleManager.RaffleType.Mega));

    // 5. Calculate expected staker rewards (5% of total pots)
    uint256 totalPots = smallTarget + mediumTarget + largeTarget + megaTarget;
    uint256 expectedTotal = totalPots * 500 / 10000; // 5%

    // 6. Verify staking received all rewards
    uint256 stakingUsdcAfter = usdc.balanceOf(address(staking));
    assertApproxEqAbs(
        stakingUsdcAfter - stakingUsdcBefore,
        expectedTotal,
        10e6,
        "Staking should receive 5% from all 4 raffle types"
    );

    // 7. Fast forward to end of epoch
    uint256 epochEnd = staking.epochEndsAtUSDC();
    vm.warp(epochEnd + 1);

    // 8. Charlie claims rewards from epoch 1
    vm.prank(charlie);
    staking.claim();

    // 9. Verify all raffle rounds advanced correctly
    (uint256 smallRound,,,,,) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Small));
    (uint256 mediumRound,,,,,) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Medium));
    (uint256 largeRound,,,,,) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Large));
    (uint256 megaRound,,,,,) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Mega));

    assertEq(smallRound, 2, "Small raffle should be on round 2");
    assertEq(mediumRound, 2, "Medium raffle should be on round 2");
    assertEq(largeRound, 2, "Large raffle should be on round 2");
    assertEq(megaRound, 2, "Mega raffle should be on round 2");
}


    // ========================================
    // CONCURRENT USERS
    // ========================================

    function testConcurrentUsers_AllActivitiesAtOnce() public {
        // Setup: Everyone has different roles
    
        // 1. Stakers stake
        vm.prank(charlie);
        staking.stake(15_000e18); // Charlie stakes more
    
        vm.prank(dave);
        staking.stake(5_000e18);  // Dave stakes less

        // 2. Alice plays raffle (partial)
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 50);

        // 3. Bob plays RPS
        vm.prank(bob);
        uint256 gameId = rps.play(10_000e18, uint8(RpsManager.Move.Scissors));
        uint256 rpsRequestId = mockRng.nextRequestId() - 1; // Track RPS requestId

        // 4. Alice completes raffle round
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 50);
        uint256 raffleRequestId = mockRng.nextRequestId() - 1; // Track Raffle requestId

        // 5. Settle raffle (use correct requestId)
        mockRng.fulfill(address(raffle), raffleRequestId, 12345);
        vm.prank(alice);
        raffle.reveal(uint8(RaffleManager.RaffleType.Small));

        // 6. Settle RPS (use correct requestId)
        mockRng.fulfill(address(rps), rpsRequestId, 0); // Rock beats Scissors
        rps.settle(gameId);

        // 7. Fast forward
        uint256 epochEnd = staking.epochEndsAtUSDC();
        vm.warp(epochEnd + 1);

        // 8. Check proportional rewards (Charlie staked 3x Dave's amount)
        uint256 charlieUsdcEarned = staking.earnedUSDC(charlie);
        uint256 daveUsdcEarned = staking.earnedUSDC(dave);

        // Charlie should earn ~3x Dave
        assertApproxEqAbs(
            charlieUsdcEarned,
            daveUsdcEarned * 3,
            1e6,
            "Charlie earned ~3x Dave (proportional to stake)"
        );
    }
}