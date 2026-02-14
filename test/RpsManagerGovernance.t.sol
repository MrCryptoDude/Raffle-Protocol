// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
import "../src/RpsManager.sol";
import "../src/BRRR.sol";
import "../src/StakingRewards.sol";
import "../src/mocks/MockRNG.sol";

/**
 * @title RpsManagerGovernance Test
 * @notice Tests governance functions and safety boundaries for RpsManager
 */
contract RpsManagerGovernanceTest is Test {
    RpsManager public rps;
    BRRR public brrr;
    StakingRewards public staking;
    MockRNG public mockRng;

    address public governance = address(0x1111); // Simulates Timelock
    address public alice = address(0x2222);
    address public bob = address(0x3333);
    address public treasury = address(0x4444);

    uint256 constant INITIAL_HOUSE_TREASURY = 1_000_000e18; // 1M BRRR
    uint256 constant PLAYER_BALANCE = 100_000e18; // 100k BRRR

    function setUp() public {
        // Deploy core contracts
        brrr = new BRRR("BRRR", "BRRR", address(this));
        
        // Deploy staking (we need a mock USDC for this, let's use BRRR as placeholder)
        staking = new StakingRewards(
            address(brrr), // stakingToken
            address(brrr), // usdc (using BRRR as mock)
            address(brrr), // brrr rewards
            address(this)  // owner
        );

        // Deploy mock RNG
        mockRng = new MockRNG();

        // Deploy RpsManager with governance as owner
        rps = new RpsManager(
            address(brrr),
            address(mockRng),
            address(staking),
            governance // Timelock owns this
        );

        staking.setBRRRDistributor(address(rps), true);

        // Fund house treasury
        brrr.transfer(address(rps), INITIAL_HOUSE_TREASURY);

        // Fund players
        brrr.transfer(alice, PLAYER_BALANCE);
        brrr.transfer(bob, PLAYER_BALANCE);

        // Players approve RPS contract
        vm.prank(alice);
        brrr.approve(address(rps), type(uint256).max);

        vm.prank(bob);
        brrr.approve(address(rps), type(uint256).max);
    }

    // ========================================
    // GOVERNANCE FUNCTION TESTS
    // ========================================

    function testWithdrawTreasury_Success() public {
        uint256 houseBefore = brrr.balanceOf(address(rps));
        uint256 treasuryBefore = brrr.balanceOf(treasury);
        uint256 withdrawAmount = 100_000e18;

        // Governance withdraws treasury
        vm.prank(governance);
        rps.withdrawTreasury(treasury, withdrawAmount);

        assertEq(
            brrr.balanceOf(address(rps)),
            houseBefore - withdrawAmount,
            "House balance should decrease"
        );
        assertEq(
            brrr.balanceOf(treasury),
            treasuryBefore + withdrawAmount,
            "Treasury should receive funds"
        );
    }

    function testWithdrawTreasury_OnlyOwner() public {
        uint256 withdrawAmount = 100_000e18;

        // Alice (not governance) tries to withdraw
        vm.prank(alice);
        vm.expectRevert();
        rps.withdrawTreasury(treasury, withdrawAmount);
    }

    function testWithdrawTreasury_RevertZeroAddress() public {
        vm.prank(governance);
        vm.expectRevert(bytes("to=0"));
        rps.withdrawTreasury(address(0), 100e18);
    }

    function testWithdrawTreasury_RevertZeroAmount() public {
        vm.prank(governance);
        vm.expectRevert(bytes("amount=0"));
        rps.withdrawTreasury(treasury, 0);
    }

    function testSetRNG_Success() public {
        address newRng = address(0x5555);

        vm.prank(governance);
        rps.setRNG(newRng);

        assertEq(address(rps.rng()), newRng, "RNG should be updated");
    }

    function testSetRNG_OnlyOwner() public {
        address newRng = address(0x5555);

        vm.prank(alice);
        vm.expectRevert();
        rps.setRNG(newRng);
    }

    function testSetStaking_Success() public {
        address newStaking = address(0x6666);

        vm.prank(governance);
        rps.setStaking(newStaking);

        assertEq(address(rps.staking()), newStaking, "Staking should be updated");
    }

    function testSetStaking_OnlyOwner() public {
        address newStaking = address(0x6666);

        vm.prank(alice);
        vm.expectRevert();
        rps.setStaking(newStaking);
    }

    // ========================================
    // SAFETY BOUNDARY TESTS
    // ========================================

    function testCannotStealPlayerWinnings() public {
        // Alice plays and wins
        uint256 betAmount = 10_000e18;
        
        vm.prank(alice);
        uint256 gameId = rps.play(betAmount, uint8(RpsManager.Move.Rock));

        // Get the requestId from the game
        (,,,, uint256 requestId,,,,) = rps.games(gameId);

        // Fulfill RNG to make Alice win (Rock beats Scissors)
        mockRng.fulfill(address(rps), requestId, 2); // House plays Scissors

        // Settle the game
        rps.settle(gameId);

        // Alice should have received her winnings immediately
        // Governance cannot withdraw player winnings because they're already paid out
        
        uint256 houseTreasuryAfter = brrr.balanceOf(address(rps));

        // House treasury should have LESS than before (paid out Alice's win)
        assertLt(
            houseTreasuryAfter,
            INITIAL_HOUSE_TREASURY,
            "House treasury should decrease after player win"
        );

        // Governance can only withdraw what remains in house treasury
        vm.prank(governance);
        rps.withdrawTreasury(treasury, houseTreasuryAfter);

        // Contract should be drained (all house funds moved)
        assertEq(brrr.balanceOf(address(rps)), 0, "House should be empty");

        // But Alice keeps her winnings (already paid out)
        assertGt(
            brrr.balanceOf(alice),
            PLAYER_BALANCE, // She started with this
            "Alice should have her winnings"
        );
    }

    function testPlayerFundsAreImmediatelyPaid() public {
        // Alice plays and loses
        uint256 betAmount = 10_000e18;
        uint256 aliceBalanceBefore = brrr.balanceOf(alice);
        
        vm.prank(alice);
        uint256 gameId = rps.play(betAmount, uint8(RpsManager.Move.Rock));

        // Alice's balance should decrease by bet
        assertEq(
            brrr.balanceOf(alice),
            aliceBalanceBefore - betAmount,
            "Bet should be taken"
        );

        // Get the requestId from the game
        (,,,, uint256 requestId,,,,) = rps.games(gameId);

        // Fulfill RNG to make house win (Rock vs Paper)
        mockRng.fulfill(address(rps), requestId, 1); // House plays Paper

        uint256 houseBefore = brrr.balanceOf(address(rps));

        // Settle the game
        rps.settle(gameId);

        // House wins: bet is already in contract, only fee goes out
        // Fee = 1% = 100 BRRR
        uint256 expectedFee = betAmount / 100;

        assertApproxEqAbs(
            brrr.balanceOf(address(rps)),
            houseBefore - expectedFee,  // Balance decreases by fee amount
            1e18, // 1 BRRR tolerance for rounding
            "House balance should decrease by fee amount (bet already in contract)"
        );

        // Verify no "pending claims" exist - all settled immediately
        (,,,,, RpsManager.Outcome outcome,,,bool settled) = rps.games(gameId);
        assertEq(uint8(outcome), uint8(RpsManager.Outcome.HouseWin), "Should be house win");
        assertTrue(settled, "Game should be settled");
    }

    function testGovernanceCannotBlockPlayers() public {
        // Even if governance wanted to be malicious, players can still play
        uint256 betAmount = 10_000e18;

        // Alice plays
        vm.prank(alice);
        uint256 gameId1 = rps.play(betAmount, uint8(RpsManager.Move.Rock));

        // Bob plays
        vm.prank(bob);
        uint256 gameId2 = rps.play(betAmount, uint8(RpsManager.Move.Paper));

        // Both games should exist
        (address player1,,,,,,,,) = rps.games(gameId1);
        (address player2,,,,,,,,) = rps.games(gameId2);

        assertEq(player1, alice, "Game 1 should be Alice's");
        assertEq(player2, bob, "Game 2 should be Bob's");

        // Get requestIds
        (,,,, uint256 requestId1,,,,) = rps.games(gameId1);
        (,,,, uint256 requestId2,,,,) = rps.games(gameId2);

        // Fulfill both with same outcome (Tie for Rock vs Rock, Win for Paper vs Rock)
        mockRng.fulfill(address(rps), requestId1, 0); // Rock
        mockRng.fulfill(address(rps), requestId2, 0); // Rock

        // Players can settle their own games permissionlessly
        rps.settle(gameId1);
        rps.settle(gameId2);

        // Both should be settled
        (,,,,, RpsManager.Outcome outcome1,,,bool settled1) = rps.games(gameId1);
        (,,,,, RpsManager.Outcome outcome2,,,bool settled2) = rps.games(gameId2);

        assertTrue(settled1, "Game 1 should be settled");
        assertTrue(settled2, "Game 2 should be settled");
        assertEq(uint8(outcome1), uint8(RpsManager.Outcome.Tie), "Game 1 outcome");
        assertEq(uint8(outcome2), uint8(RpsManager.Outcome.PlayerWin), "Game 2 outcome");
    }

    // ========================================
    // INTEGRATION TEST
    // ========================================

    function testFullGameCycleWithGovernanceWithdrawal() public {
        uint256 betAmount = 10_000e18;
        
        // 1. Alice plays and LOSES (house wins)
        vm.prank(alice);
        uint256 gameId1 = rps.play(betAmount, uint8(RpsManager.Move.Rock));
        
        (,,,, uint256 requestId1,,,,) = rps.games(gameId1);
        mockRng.fulfill(address(rps), requestId1, 1); // House plays Paper (beats Rock)
        rps.settle(gameId1);

        uint256 houseAfterWin = brrr.balanceOf(address(rps));
        assertGt(houseAfterWin, INITIAL_HOUSE_TREASURY, "House should profit");

        // 2. Bob plays and WINS (house loses)
        vm.prank(bob);
        uint256 gameId2 = rps.play(betAmount, uint8(RpsManager.Move.Paper));
        
        (,,,, uint256 requestId2,,,,) = rps.games(gameId2);
        mockRng.fulfill(address(rps), requestId2, 0); // House plays Rock (loses to Paper)
        rps.settle(gameId2);

        uint256 houseAfterLoss = brrr.balanceOf(address(rps));
        assertLt(houseAfterLoss, houseAfterWin, "House should pay out win");

        // 3. Governance withdraws some surplus
        uint256 withdrawAmount = 50_000e18;
        
        vm.prank(governance);
        rps.withdrawTreasury(treasury, withdrawAmount);

        assertEq(
            brrr.balanceOf(address(rps)),
            houseAfterLoss - withdrawAmount,
            "House balance after withdrawal"
        );
        assertEq(
            brrr.balanceOf(treasury),
            withdrawAmount,
            "Treasury should receive withdrawal"
        );

        // 4. House can still operate (has enough for new games)
        assertGt(
            brrr.balanceOf(address(rps)),
            rps.MAX_BET(),
            "House should still be solvent"
        );
    }
}
