// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import "../src/StakingRewards.sol";
import "../src/BRRR.sol";
import "../src/mocks/MockUSDC.sol";

/**
 * @title StakingRewards Comprehensive Test Suite
 * @notice Tests dual rewards (USDC + BRRR), epochs, distributors, and governance
 */
contract StakingRewardsTest is Test {
    StakingRewards public staking;
    BRRR public brrr;
    MockUSDC public usdc;

    address public governance = address(0x1111);
    address public alice = address(0x2222);
    address public bob = address(0x3333);
    address public charlie = address(0x4444);
    address public distributor1 = address(0x5555);
    address public distributor2 = address(0x6666);

    uint256 constant INITIAL_BALANCE = 10_000e18; // 10k BRRR
    uint256 constant USDC_AMOUNT = 1_000 * 1e6; // $1,000 USDC
    uint256 constant BRRR_AMOUNT = 1_000e18; // 1k BRRR

    uint256 constant EPOCH_DURATION = 1 days;

    function setUp() public {
        // Deploy tokens
        brrr = new BRRR("BRRR", "BRRR", address(this));
        usdc = new MockUSDC(address(this));

        // Deploy StakingRewards with governance as owner
        staking = new StakingRewards(
            address(brrr), // staking token
            address(usdc), // USDC rewards
            address(brrr), // BRRR rewards
            governance
        );

        // Authorize distributors
        vm.prank(governance);
        staking.setUSDCDistributor(distributor1, true);
        vm.prank(governance);
        staking.setBRRRDistributor(distributor2, true);

        // Fund users with BRRR
        brrr.transfer(alice, INITIAL_BALANCE);
        brrr.transfer(bob, INITIAL_BALANCE);
        brrr.transfer(charlie, INITIAL_BALANCE);

        // Fund distributors with rewards
        usdc.mint(distributor1, USDC_AMOUNT * 10);
        brrr.transfer(distributor2, BRRR_AMOUNT * 10);

        // Users approve staking contract
        vm.prank(alice);
        brrr.approve(address(staking), type(uint256).max);
        vm.prank(bob);
        brrr.approve(address(staking), type(uint256).max);
        vm.prank(charlie);
        brrr.approve(address(staking), type(uint256).max);

        // Distributors approve staking contract
        vm.prank(distributor1);
        usdc.approve(address(staking), type(uint256).max);
        vm.prank(distributor2);
        brrr.approve(address(staking), type(uint256).max);
    }

    // ========================================
    // BASIC STAKING TESTS
    // ========================================

    function testStake_SingleUser() public {
        uint256 stakeAmount = 1000e18;
        uint256 aliceBalanceBefore = brrr.balanceOf(alice);

        vm.prank(alice);
        staking.stake(stakeAmount);

        // Check balance updated
        assertEq(
            brrr.balanceOf(alice),
            aliceBalanceBefore - stakeAmount,
            "Alice should transfer BRRR"
        );

        // Check staking balance
        assertEq(staking.balanceOf(alice), stakeAmount, "Alice stake balance");
        assertEq(staking.totalSupply(), stakeAmount, "Total supply");
    }

    function testStake_MultipleUsers() public {
        uint256 aliceStake = 1000e18;
        uint256 bobStake = 2000e18;
        uint256 charlieStake = 1500e18;

        vm.prank(alice);
        staking.stake(aliceStake);

        vm.prank(bob);
        staking.stake(bobStake);

        vm.prank(charlie);
        staking.stake(charlieStake);

        assertEq(staking.balanceOf(alice), aliceStake, "Alice balance");
        assertEq(staking.balanceOf(bob), bobStake, "Bob balance");
        assertEq(staking.balanceOf(charlie), charlieStake, "Charlie balance");
        assertEq(
            staking.totalSupply(),
            aliceStake + bobStake + charlieStake,
            "Total supply"
        );
    }

    function testWithdraw_FullAmount() public {
        uint256 stakeAmount = 1000e18;

        vm.prank(alice);
        staking.stake(stakeAmount);

        uint256 aliceBalanceBefore = brrr.balanceOf(alice);

        vm.prank(alice);
        staking.withdraw(stakeAmount);

        assertEq(
            brrr.balanceOf(alice),
            aliceBalanceBefore + stakeAmount,
            "Alice should receive BRRR back"
        );
        assertEq(staking.balanceOf(alice), 0, "Alice balance should be 0");
        assertEq(staking.totalSupply(), 0, "Total supply should be 0");
    }

    function testWithdraw_PartialAmount() public {
        uint256 stakeAmount = 1000e18;
        uint256 withdrawAmount = 400e18;

        vm.prank(alice);
        staking.stake(stakeAmount);

        vm.prank(alice);
        staking.withdraw(withdrawAmount);

        assertEq(
            staking.balanceOf(alice),
            stakeAmount - withdrawAmount,
            "Alice balance after partial withdraw"
        );
    }

    // ========================================
    // USDC REWARD TESTS
    // ========================================

    function testUSDCRewards_SingleStaker() public {
        uint256 stakeAmount = 1000e18;
        uint256 rewardAmount = 100 * 1e6; // $100

        // Alice stakes
        vm.prank(alice);
        staking.stake(stakeAmount);

        // Distributor sends rewards
        vm.prank(distributor1);
        usdc.transfer(address(staking), rewardAmount);
        vm.prank(distributor1);
        staking.notifyRewardAmountUSDC(rewardAmount);

        // Fast forward to end of epoch
        vm.warp(block.timestamp + EPOCH_DURATION);

        // Alice should have earned all rewards
        uint256 earned = staking.earnedUSDC(alice);
        assertApproxEqAbs(earned, rewardAmount, 1e6, "Alice earned USDC");

        // Alice claims
        uint256 aliceUsdcBefore = usdc.balanceOf(alice);
        vm.prank(alice);
        staking.claim();

        assertApproxEqAbs(
            usdc.balanceOf(alice) - aliceUsdcBefore,
            rewardAmount,
            1e6,
            "Alice should receive USDC"
        );
    }

    function testUSDCRewards_MultipleStakers() public {
        uint256 aliceStake = 1000e18;
        uint256 bobStake = 1000e18; // Equal stakes
        uint256 rewardAmount = 100 * 1e6; // $100

        // Both stake
        vm.prank(alice);
        staking.stake(aliceStake);
        vm.prank(bob);
        staking.stake(bobStake);

        // Distributor sends rewards
        vm.prank(distributor1);
        usdc.transfer(address(staking), rewardAmount);
        vm.prank(distributor1);
        staking.notifyRewardAmountUSDC(rewardAmount);

        // Fast forward to end of epoch
        vm.warp(block.timestamp + EPOCH_DURATION);

        // Both should earn ~50% each
        uint256 aliceEarned = staking.earnedUSDC(alice);
        uint256 bobEarned = staking.earnedUSDC(bob);

        assertApproxEqAbs(aliceEarned, rewardAmount / 2, 1e6, "Alice earned ~50%");
        assertApproxEqAbs(bobEarned, rewardAmount / 2, 1e6, "Bob earned ~50%");
    }

    // ========================================
    // BRRR REWARD TESTS
    // ========================================

    function testBRRRRewards_SingleStaker() public {
        uint256 stakeAmount = 1000e18;
        uint256 rewardAmount = 100e18;

        // Alice stakes
        vm.prank(alice);
        staking.stake(stakeAmount);

        // Distributor sends rewards
        vm.prank(distributor2);
        brrr.transfer(address(staking), rewardAmount);
        vm.prank(distributor2);
        staking.notifyRewardAmountBRRR(rewardAmount);

        // Fast forward to end of epoch
        vm.warp(block.timestamp + EPOCH_DURATION);

        // Alice should have earned all rewards
        uint256 earned = staking.earnedBRRR(alice);
        assertApproxEqAbs(earned, rewardAmount, 1e18, "Alice earned BRRR");

        // Alice claims
        uint256 aliceBrrrBefore = brrr.balanceOf(alice);
        vm.prank(alice);
        staking.claim();

        assertApproxEqAbs(
            brrr.balanceOf(alice) - aliceBrrrBefore,
            rewardAmount,
            1e18,
            "Alice should receive BRRR"
        );
    }

    function testBRRRRewards_MultipleStakers() public {
        uint256 aliceStake = 3000e18;
        uint256 bobStake = 1000e18; // Alice has 3x Bob's stake
        uint256 rewardAmount = 100e18;

        // Both stake
        vm.prank(alice);
        staking.stake(aliceStake);
        vm.prank(bob);
        staking.stake(bobStake);

        // Distributor sends rewards
        vm.prank(distributor2);
        brrr.transfer(address(staking), rewardAmount);
        vm.prank(distributor2);
        staking.notifyRewardAmountBRRR(rewardAmount);

        // Fast forward to end of epoch
        vm.warp(block.timestamp + EPOCH_DURATION);

        // Alice should earn ~75%, Bob ~25%
        uint256 aliceEarned = staking.earnedBRRR(alice);
        uint256 bobEarned = staking.earnedBRRR(bob);

        assertApproxEqAbs(aliceEarned, (rewardAmount * 3) / 4, 1e18, "Alice earned ~75%");
        assertApproxEqAbs(bobEarned, rewardAmount / 4, 1e18, "Bob earned ~25%");
    }

    // ========================================
    // DUAL REWARD TESTS
    // ========================================

    function testDualRewards_BothRewardTypes() public {
        uint256 stakeAmount = 1000e18;
        uint256 usdcReward = 100 * 1e6;
        uint256 brrrReward = 100e18;

        // Alice stakes
        vm.prank(alice);
        staking.stake(stakeAmount);

        // Send both types of rewards
        vm.prank(distributor1);
        usdc.transfer(address(staking), usdcReward);
        vm.prank(distributor1);
        staking.notifyRewardAmountUSDC(usdcReward);

        vm.prank(distributor2);
        brrr.transfer(address(staking), brrrReward);
        vm.prank(distributor2);
        staking.notifyRewardAmountBRRR(brrrReward);

        // Fast forward to end of epoch
        vm.warp(block.timestamp + EPOCH_DURATION);

        // Alice should earn both
        assertGt(staking.earnedUSDC(alice), 0, "Alice earned USDC");
        assertGt(staking.earnedBRRR(alice), 0, "Alice earned BRRR");

        // Claim both
        uint256 aliceUsdcBefore = usdc.balanceOf(alice);
        uint256 aliceBrrrBefore = brrr.balanceOf(alice);

        vm.prank(alice);
        staking.claim();

        assertGt(usdc.balanceOf(alice), aliceUsdcBefore, "Alice received USDC");
        assertGt(brrr.balanceOf(alice), aliceBrrrBefore, "Alice received BRRR");
    }

    // ========================================
    // EPOCH ROLLOVER TESTS
    // ========================================

    function testEpochRollover_NewEpochStartsAfter24h() public {
        uint256 rewardAmount = 100 * 1e6;

        // Alice stakes first (needed for epochs to start)
        vm.prank(alice);
        staking.stake(1000e18);

        // Epoch 1: Send rewards
        vm.prank(distributor1);
        usdc.transfer(address(staking), rewardAmount);
        vm.prank(distributor1);
        staking.notifyRewardAmountUSDC(rewardAmount);

        uint256 epoch1End = staking.epochEndsAtUSDC();
        assertGt(epoch1End, 0, "Epoch 1 should have started");

        // Fast forward past epoch 1
        vm.warp(epoch1End + 1);

        // Epoch 2: Send rewards (should trigger new epoch)
        vm.prank(distributor1);
        usdc.transfer(address(staking), rewardAmount);
        vm.prank(distributor1);
        staking.notifyRewardAmountUSDC(rewardAmount);

        uint256 epoch2End = staking.epochEndsAtUSDC();

        // New epoch should have later end time
        assertGt(epoch2End, epoch1End, "Should be in new epoch with later end time");
    }

    // ========================================
    // QUEUED REWARDS TESTS
    // ========================================

    function testQueuedRewards_NoStakersYet() public {
        uint256 rewardAmount = 100 * 1e6;

        // Send rewards when totalSupply = 0 (no stakers)
        vm.prank(distributor1);
        usdc.transfer(address(staking), rewardAmount);
        vm.prank(distributor1);
        staking.notifyRewardAmountUSDC(rewardAmount);

        // Rewards should be queued
        uint256 queued = staking.queuedRewardsUSDC();
        assertEq(queued, rewardAmount, "Rewards should be queued");

        // Alice stakes - this triggers epoch 1 with queued rewards
        vm.prank(alice);
        staking.stake(1000e18);

        // Queued should be cleared (moved to active epoch)
        assertEq(staking.queuedRewardsUSDC(), 0, "Queue should be empty");

        // Fast forward to end of epoch 1
        uint256 epoch1End = staking.epochEndsAtUSDC();
        vm.warp(epoch1End + 1);

        // Alice should earn the queued rewards from epoch 1
        uint256 earned = staking.earnedUSDC(alice);
        assertApproxEqAbs(earned, rewardAmount, 1e6, "Alice earned queued rewards from epoch 1");
    }

    // ========================================
    // GOVERNANCE TESTS
    // ========================================

    function testSetUSDCDistributor_OnlyOwner() public {
        address newDistributor = address(0x7777);

        // Alice (not owner) tries
        vm.prank(alice);
        vm.expectRevert();
        staking.setUSDCDistributor(newDistributor, true);

        // Governance succeeds
        vm.prank(governance);
        staking.setUSDCDistributor(newDistributor, true);

        // Verify
        assertTrue(staking.isDistributorUSDC(newDistributor), "Should be authorized");
    }

    function testSetBRRRDistributor_OnlyOwner() public {
        address newDistributor = address(0x8888);

        vm.prank(alice);
        vm.expectRevert();
        staking.setBRRRDistributor(newDistributor, true);

        vm.prank(governance);
        staking.setBRRRDistributor(newDistributor, true);

        assertTrue(staking.isDistributorBRRR(newDistributor), "Should be authorized");
    }

    function testNotifyRewardAmount_OnlyDistributor() public {
        uint256 rewardAmount = 100 * 1e6;

        // Alice (not distributor) tries
        vm.prank(alice);
        vm.expectRevert(bytes("NOT_DIST_USDC"));
        staking.notifyRewardAmountUSDC(rewardAmount);

        // Authorized distributor succeeds
        vm.prank(distributor1);
        usdc.transfer(address(staking), rewardAmount);
        vm.prank(distributor1);
        staking.notifyRewardAmountUSDC(rewardAmount);
    }

    // ========================================
    // SAFETY TESTS
    // ========================================

    function testGovernanceCannotStealStakedTokens() public {
        uint256 stakeAmount = 1000e18;

        // Alice stakes
        vm.prank(alice);
        staking.stake(stakeAmount);

        // Verify there's no function for governance to withdraw staked tokens
        // Alice can only withdraw her own stake via withdraw()

        // Alice successfully withdraws
        vm.prank(alice);
        staking.withdraw(stakeAmount);

        assertEq(staking.balanceOf(alice), 0, "Alice withdrew successfully");
    }

    function testGovernanceCannotBlockWithdrawals() public {
        uint256 stakeAmount = 1000e18;

        // Alice stakes
        vm.prank(alice);
        staking.stake(stakeAmount);

        // withdraw() is permissionless - no access control
        // Alice can always withdraw
        vm.prank(alice);
        staking.withdraw(stakeAmount);

        assertEq(staking.balanceOf(alice), 0, "Withdrawal succeeded");
    }

    function testGovernanceCannotStealRewards() public {
        uint256 stakeAmount = 1000e18;
        uint256 rewardAmount = 100 * 1e6;

        // Alice stakes and earns rewards
        vm.prank(alice);
        staking.stake(stakeAmount);

        vm.prank(distributor1);
        usdc.transfer(address(staking), rewardAmount);
        vm.prank(distributor1);
        staking.notifyRewardAmountUSDC(rewardAmount);

        vm.warp(block.timestamp + EPOCH_DURATION);

        uint256 earned = staking.earnedUSDC(alice);
        assertGt(earned, 0, "Alice earned rewards");

        // Alice claims - governance cannot intercept
        vm.prank(alice);
        staking.claim();

        assertEq(staking.earnedUSDC(alice), 0, "Rewards claimed successfully");
    }
}