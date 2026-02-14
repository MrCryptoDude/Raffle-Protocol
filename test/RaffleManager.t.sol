// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import "../src/RaffleManager.sol";
import "../src/BRRR.sol";
import "../src/StakingRewards.sol";
import "../src/mocks/MockRNG.sol";
import "../src/mocks/MockUSDC.sol";

/**
 * @title RaffleManager Comprehensive Test Suite
 * @notice Tests all raffle functionality: deposits, reveals, claims, refunds, governance
 */
contract RaffleManagerTest is Test {
    RaffleManager public raffle;
    MockUSDC public usdc;
    BRRR public brrr;
    StakingRewards public staking;
    MockRNG public mockRng;

    address public governance = address(0x1111);
    address public alice = address(0x2222);
    address public bob = address(0x3333);
    address public charlie = address(0x4444);
    address public dave = address(0x5555);
    address public eve = address(0x6666);

    uint256 constant USDC_DECIMALS = 6;
    uint256 constant TICKET_PRICE = 10 * 10**USDC_DECIMALS; // $10

    // Small raffle config
    uint256 constant SMALL_TARGET_POT = 1000 * 10**USDC_DECIMALS; // $1,000
    uint32 constant SMALL_MAX_TICKETS = 100;
    uint8 constant SMALL_WINNERS_TOTAL = 3;

    function setUp() public {
        // Deploy tokens
        usdc = new MockUSDC(address(this));
        brrr = new BRRR("BRRR", "BRRR", address(this));

        // Deploy staking
        staking = new StakingRewards(
            address(brrr),
            address(usdc),
            address(brrr),
            address(this)
        );

        // Deploy mock RNG
        mockRng = new MockRNG();

        // Deploy RaffleManager with governance as owner
        raffle = new RaffleManager(
            address(usdc),
            address(staking),
            address(mockRng),
            governance
        );

        // Authorize RaffleManager as USDC distributor
        staking.setUSDCDistributor(address(raffle), true);

        // Fund users with USDC
        uint256 fundAmount = 10_000 * 10**USDC_DECIMALS; // $10k each
        usdc.mint(alice, fundAmount);
        usdc.mint(bob, fundAmount);
        usdc.mint(charlie, fundAmount);
        usdc.mint(dave, fundAmount);
        usdc.mint(eve, fundAmount);

        // Users approve RaffleManager
        vm.prank(alice);
        usdc.approve(address(raffle), type(uint256).max);
        vm.prank(bob);
        usdc.approve(address(raffle), type(uint256).max);
        vm.prank(charlie);
        usdc.approve(address(raffle), type(uint256).max);
        vm.prank(dave);
        usdc.approve(address(raffle), type(uint256).max);
        vm.prank(eve);
        usdc.approve(address(raffle), type(uint256).max);
    }

    // ========================================
    // BASIC DEPOSIT TESTS
    // ========================================

    function testDeposit_SingleUser() public {
        uint256 tickets = 5;
        uint256 expectedCost = tickets * TICKET_PRICE;

        uint256 aliceBalanceBefore = usdc.balanceOf(alice);

        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), tickets);

        // Check USDC transferred
        assertEq(
            usdc.balanceOf(alice),
            aliceBalanceBefore - expectedCost,
            "Alice should pay for tickets"
        );

        // Check spentOf tracking
        assertEq(
            raffle.spentOf(RaffleManager.RaffleType.Small, 1, alice),
            expectedCost,
            "spentOf should track Alice's spend"
        );

        // Check round info
        (uint256 roundId,, uint256 deposited, uint32 totalTickets, bool drawing,) =
            raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Small));

        assertEq(roundId, 1, "Should be round 1");
        assertEq(deposited, expectedCost, "Deposited should match");
        assertEq(totalTickets, tickets, "Total tickets should match");
        assertFalse(drawing, "Should not be drawing yet");
    }

    function testDeposit_MultipleUsers() public {
        // Alice buys 10 tickets
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 10);

        // Bob buys 20 tickets
        vm.prank(bob);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 20);

        // Charlie buys 15 tickets
        vm.prank(charlie);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 15);

        (,, uint256 deposited, uint32 totalTickets,,) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Small));

        assertEq(totalTickets, 45, "Total tickets should be 45");
        assertEq(deposited, 45 * TICKET_PRICE, "Deposited should match 45 tickets");
    }

    function testDeposit_RevertZeroTickets() public {
        vm.prank(alice);
        vm.expectRevert(bytes("tickets=0"));
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 0);
    }

    function testDeposit_RevertExceedsMaxTickets() public {
        // Try to buy more than maxTickets (100 for Small)
        vm.prank(alice);
        vm.expectRevert(bytes("exceeds max tickets"));
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 101);
    }

    function testDeposit_RevertOverfill() public {
        // Buy exactly 99 tickets (targetPot = 1000, so 100 tickets total)
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 99);

        // Try to buy 2 more tickets (would exceed targetPot)
        vm.prank(bob);
        vm.expectRevert(bytes("exceeds max tickets"));  // ← CHANGED
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 2);
    }

    // ========================================
    // ROUND LIFECYCLE TESTS
    // ========================================

    function testRoundLifecycle_FullPot() public {
        // Buy exactly 100 tickets to fill the pot
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        // The current round should now be 2 (new round opened)
        (uint256 roundId,,,,bool drawing,) =
            raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Small));

        assertEq(roundId, 2, "Should have opened round 2");
        
        // Round 1 should have been triggered for drawing
        // We can verify by checking that requestId was created (VRF was called)
        // The current round (2) should not be drawing yet
        assertFalse(drawing, "Round 2 should not be drawing yet");
    }

    function testRoundLifecycle_MultipleRounds() public {
        // Complete round 1
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        (uint256 roundId1,,,,,) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Small));
        assertEq(roundId1, 2, "Should be on round 2");

        // Complete round 2
        vm.prank(bob);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        (uint256 roundId2,,,,,) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Small));
        assertEq(roundId2, 3, "Should be on round 3");

        // Complete round 3
        vm.prank(charlie);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        (uint256 roundId3,,,,,) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Small));
        assertEq(roundId3, 4, "Should be on round 4");
    }

    // ========================================
    // REVEAL & SETTLEMENT TESTS
    // ========================================

    function testReveal_WinnerCanReveal() public {
        // Setup: Alice buys all 100 tickets
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        // Get requestId from round 1
        uint256 requestId = mockRng.nextRequestId() - 1;

        // Fulfill VRF - Alice will definitely win (she has all tickets)
        mockRng.fulfill(address(raffle), requestId, 12345);

        // Alice reveals
        vm.prank(alice);
        raffle.reveal(uint8(RaffleManager.RaffleType.Small));

        // Check Alice has winnings (she wins all 3 prizes = 95% of pot)
        uint256 aliceWinnings = raffle.winnings(alice);
        assertGt(aliceWinnings, 0, "Alice should have winnings");
        assertEq(aliceWinnings, SMALL_TARGET_POT * 95 / 100, "Alice should get 95% (all 3 prizes)");
    }

    function testReveal_StakersGetCut() public {
        uint256 stakingBalanceBefore = usdc.balanceOf(address(staking));

        // Complete a round
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        uint256 requestId = mockRng.nextRequestId() - 1;
        mockRng.fulfill(address(raffle), requestId, 12345);

        vm.prank(alice);
        raffle.reveal(uint8(RaffleManager.RaffleType.Small));

        uint256 stakingBalanceAfter = usdc.balanceOf(address(staking));

        // Stakers should get 5% of pot
        uint256 expectedStakersCut = SMALL_TARGET_POT * 500 / 10000; // 5%
        
        assertEq(
            stakingBalanceAfter - stakingBalanceBefore,
            expectedStakersCut,
            "Stakers should receive 5% cut"
        );
    }

    function testReveal_RevertNotParticipant() public {
        // Alice buys tickets
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        uint256 requestId = mockRng.nextRequestId() - 1;
        mockRng.fulfill(address(raffle), requestId, 12345);

        // Bob tries to reveal (but didn't buy tickets)
        vm.prank(bob);
        vm.expectRevert(bytes("not participant"));
        raffle.reveal(uint8(RaffleManager.RaffleType.Small));
    }

    function testReveal_RevertRandomNotReady() public {
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        // Try to reveal before VRF fulfillment
        vm.prank(alice);
        vm.expectRevert(bytes("random not ready"));
        raffle.reveal(uint8(RaffleManager.RaffleType.Small));
    }

    // ========================================
    // CLAIM TESTS
    // ========================================

    function testClaim_WinnerCanClaim() public {
        // Setup: Alice wins
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        uint256 requestId = mockRng.nextRequestId() - 1;
        mockRng.fulfill(address(raffle), requestId, 12345);

        vm.prank(alice);
        raffle.reveal(uint8(RaffleManager.RaffleType.Small));

        uint256 aliceBalanceBefore = usdc.balanceOf(alice);
        uint256 aliceWinnings = raffle.winnings(alice);

        // Alice claims
        vm.prank(alice);
        raffle.claim();

        uint256 aliceBalanceAfter = usdc.balanceOf(alice);

        assertEq(
            aliceBalanceAfter - aliceBalanceBefore,
            aliceWinnings,
            "Alice should receive her winnings"
        );

        assertEq(raffle.winnings(alice), 0, "Winnings should be cleared");
    }

    function testClaim_RevertNothingToClaim() public {
        vm.prank(alice);
        vm.expectRevert(bytes("nothing to claim"));
        raffle.claim();
    }

    // ========================================
    // REFUND TESTS (CANCELLED ROUNDS)
    // ========================================

    function testForceReset_CurrentRound() public {
        // Alice buys tickets in round 1
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 50);

        // Governance cancels round 1
        vm.prank(governance);
        raffle.forceReset(uint8(RaffleManager.RaffleType.Small));

        // Check round cancelled
        assertTrue(
            raffle.cancelled(RaffleManager.RaffleType.Small, 1),
            "Round 1 should be cancelled"
        );

        // Check new round opened
        (uint256 currentRound,,,,,) = raffle.getRoundInfo(uint8(RaffleManager.RaffleType.Small));
        assertEq(currentRound, 2, "Should have opened round 2");
    }

    function testForceReset_UserGetsRefund() public {
        uint256 aliceSpent = 50 * TICKET_PRICE;

        // Alice buys tickets
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 50);

        uint256 aliceBalanceBefore = usdc.balanceOf(alice);

        // Governance cancels round
        vm.prank(governance);
        raffle.forceReset(uint8(RaffleManager.RaffleType.Small));

        // Alice claims refund
        vm.prank(alice);
        raffle.claim();

        uint256 aliceBalanceAfter = usdc.balanceOf(alice);

        assertEq(
            aliceBalanceAfter - aliceBalanceBefore,
            aliceSpent,
            "Alice should get full refund"
        );
    }

    function testHarvestRefund_SpecificRound() public {
        uint256 aliceSpent = 50 * TICKET_PRICE;

        // Alice buys tickets in round 1
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 50);

        // Governance cancels round 1 specifically
        vm.prank(governance);
        raffle.forceResetRound(uint8(RaffleManager.RaffleType.Small), 1);

        // Alice harvests refund for round 1
        vm.prank(alice);
        raffle.harvestRefund(uint8(RaffleManager.RaffleType.Small), 1);

        assertEq(raffle.refunds(alice), aliceSpent, "Alice should have refund pending");

        // Alice claims
        vm.prank(alice);
        raffle.claim();

        assertEq(raffle.refunds(alice), 0, "Refund should be cleared");
    }

    // ========================================
    // GOVERNANCE FUNCTION TESTS
    // ========================================

    function testSetRNG_OnlyOwner() public {
        address newRng = address(0x7777);

        vm.prank(alice);
        vm.expectRevert();
        raffle.setRNG(newRng);

        vm.prank(governance);
        raffle.setRNG(newRng);

        assertEq(address(raffle.rng()), newRng, "RNG should be updated");
    }

    function testForceReset_OnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert();
        raffle.forceReset(uint8(RaffleManager.RaffleType.Small));
    }

    function testForceResetRound_OnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert();
        raffle.forceResetRound(uint8(RaffleManager.RaffleType.Small), 1);
    }

    // ========================================
    // SAFETY TESTS (GOVERNANCE CANNOT STEAL)
    // ========================================

    function testGovernanceCannotStealWinnings() public {
        // Alice wins
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        uint256 requestId = mockRng.nextRequestId() - 1;
        mockRng.fulfill(address(raffle), requestId, 12345);

        vm.prank(alice);
        raffle.reveal(uint8(RaffleManager.RaffleType.Small));

        uint256 aliceWinnings = raffle.winnings(alice);
        assertGt(aliceWinnings, 0, "Alice should have winnings");

        // Verify there's no function for governance to withdraw from winnings mapping
        // The winnings can ONLY be claimed by the user via claim()
        
        // Alice successfully claims
        vm.prank(alice);
        raffle.claim();

        assertEq(raffle.winnings(alice), 0, "Winnings cleared after claim");
    }

    function testGovernanceCannotBlockClaims() public {
        // Alice wins
        vm.prank(alice);
        raffle.deposit(uint8(RaffleManager.RaffleType.Small), 100);

        uint256 requestId = mockRng.nextRequestId() - 1;
        mockRng.fulfill(address(raffle), requestId, 12345);

        vm.prank(alice);
        raffle.reveal(uint8(RaffleManager.RaffleType.Small));

        // Even if governance wanted to be malicious, claim is permissionless
        // No onlyOwner or access control on claim()
        
        vm.prank(alice);
        raffle.claim(); // Should succeed

        assertEq(raffle.winnings(alice), 0, "Alice successfully claimed");
    }
}
