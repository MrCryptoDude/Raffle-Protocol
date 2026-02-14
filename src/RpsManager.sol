// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "openzeppelin-contracts/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "openzeppelin-contracts/contracts/access/Ownable.sol";
import {AutomationCompatibleInterface} from "./interfaces/IAutomation.sol";

import {StakingRewards} from "./StakingRewards.sol";

interface IRNG {
    function requestRandom(address consumer) external returns (uint256 requestId);
    function getRandom(uint256 requestId) external view returns (bool ok, uint256 word);
}

/// @notice Rock Paper Scissors vs House treasury (casino model) with Chainlink Automation
contract RpsManager is ReentrancyGuard, Ownable, AutomationCompatibleInterface {
    using SafeERC20 for IERC20;

    enum Move {
        Rock,
        Paper,
        Scissors
    }

    enum Outcome {
        Pending,
        PlayerWin,
        HouseWin,
        Tie
    }

    struct Game {
        address player;
        uint256 bet;        // BRRR 18d
        uint8 playerMove;   // 0..2
        uint8 houseMove;    // 0..2 (set on settle)
        uint256 requestId;
        Outcome outcome;
        uint40 createdAt;
        uint40 resolvedAt;
        bool settled;
    }

    IERC20 public immutable brrr;
    IRNG public rng;
    StakingRewards public staking;

    // ===== Chainlink Automation =====
    address public automationForwarder;

    uint256 public constant MIN_BET = 10e18;
    uint256 public constant MAX_BET = 25_000e18;
    uint256 public constant FEE_BPS = 100; // 1%
    uint256 public constant BPS_DENOM = 10_000;

    uint256 public gameCount;
    mapping(uint256 => Game) public games;
    
    // Track unsettled games for automation
    uint256[] public unsettledGameIds;
    mapping(uint256 => uint256) public gameIdToIndex; // gameId => index in unsettledGameIds

    event AutomationForwarderSet(address indexed forwarder);
    event GameStarted(uint256 indexed gameId, address indexed player, uint256 bet, uint8 playerMove, uint256 requestId);
    event GameResolved(
        uint256 indexed gameId,
        address indexed player,
        uint8 playerMove,
        uint8 houseMove,
        Outcome outcome,
        uint256 bet,
        uint256 fee,
        uint256 payoutToPlayer
    );
    event GameSettledByAutomation(uint256 indexed gameId);

    event RNGSet(address indexed rng);
    event StakingSet(address indexed staking);
    event TreasuryWithdrawn(address indexed to, uint256 amount);

    constructor(address brrr_, address rng_, address staking_, address owner_) Ownable(owner_) {
        require(brrr_ != address(0), "brrr=0");
        require(rng_ != address(0), "rng=0");
        require(staking_ != address(0), "staking=0");

        brrr = IERC20(brrr_);
        rng = IRNG(rng_);
        staking = StakingRewards(staking_);

        emit RNGSet(rng_);
        emit StakingSet(staking_);
    }

    modifier onlyAutomationForwarder() {
        require(msg.sender == automationForwarder, "NOT_FORWARDER");
        _;
    }

    // ===== Admin =====
    
    /// @notice Set the Chainlink Automation forwarder address
    function setAutomationForwarder(address forwarder) external onlyOwner {
        automationForwarder = forwarder;
        emit AutomationForwarderSet(forwarder);
    }

    function setRNG(address rng_) external onlyOwner {
        require(rng_ != address(0), "rng=0");
        rng = IRNG(rng_);
        emit RNGSet(rng_);
    }

    function setStaking(address staking_) external onlyOwner {
        require(staking_ != address(0), "staking=0");
        staking = StakingRewards(staking_);
        emit StakingSet(staking_);
    }

    /// @notice Withdraw surplus BRRR from house treasury. Governance-only.
    function withdrawTreasury(address to, uint256 amount) external onlyOwner nonReentrant {
        require(to != address(0), "to=0");
        require(amount > 0, "amount=0");
        
        brrr.safeTransfer(to, amount);
        emit TreasuryWithdrawn(to, amount);
    }

    // ===== Chainlink Automation =====

    /// @notice Check if any game needs settlement
    function checkUpkeep(bytes calldata) external view override returns (bool upkeepNeeded, bytes memory performData) {
        uint256 len = unsettledGameIds.length;
        
        for (uint256 i = 0; i < len; i++) {
            uint256 gameId = unsettledGameIds[i];
            Game storage g = games[gameId];
            
            if (!g.settled && g.requestId != 0) {
                (bool ok,) = rng.getRandom(g.requestId);
                if (ok) {
                    return (true, abi.encode(gameId));
                }
            }
        }
        
        return (false, "");
    }

    /// @notice Settle a game via automation
    function performUpkeep(bytes calldata performData) external override onlyAutomationForwarder nonReentrant {
        uint256 gameId = abi.decode(performData, (uint256));
        
        Game storage g = games[gameId];
        require(g.player != address(0), "no game");
        require(!g.settled, "settled");

        (bool ok, uint256 word) = rng.getRandom(g.requestId);
        require(ok, "random not ready");

        _settleGame(gameId, word);
        
        emit GameSettledByAutomation(gameId);
    }

    /// @notice Get count of unsettled games
    function unsettledGameCount() external view returns (uint256) {
        return unsettledGameIds.length;
    }

    // ===== Views =====
    function houseTreasury() external view returns (uint256) {
        return brrr.balanceOf(address(this));
    }

    // ===== Gameplay =====

    /// @notice Start a game: transfers BRRR bet into contract and requests RNG.
    function play(uint256 betAmount, uint8 playerMove) external nonReentrant returns (uint256 gameId) {
        require(playerMove <= uint8(Move.Scissors), "bad move");
        require(betAmount >= MIN_BET, "bet too small");
        require(betAmount <= MAX_BET, "bet too big");

        uint256 treasuryBefore = brrr.balanceOf(address(this));
        require(treasuryBefore >= betAmount, "house treasury low");

        brrr.safeTransferFrom(msg.sender, address(this), betAmount);

        uint256 reqId = rng.requestRandom(address(this));

        gameId = ++gameCount;
        games[gameId] = Game({
            player: msg.sender,
            bet: betAmount,
            playerMove: playerMove,
            houseMove: 0,
            requestId: reqId,
            outcome: Outcome.Pending,
            createdAt: uint40(block.timestamp),
            resolvedAt: 0,
            settled: false
        });

        // Add to unsettled games list
        gameIdToIndex[gameId] = unsettledGameIds.length;
        unsettledGameIds.push(gameId);

        emit GameStarted(gameId, msg.sender, betAmount, playerMove, reqId);
    }

    /// @notice Permissionless settlement: anyone can settle once randomness is ready.
    /// @dev Kept for backwards compatibility, but Automation handles this now
    function settle(uint256 gameId) external nonReentrant {
        Game storage g = games[gameId];
        require(g.player != address(0), "no game");
        require(!g.settled, "settled");

        (bool ok, uint256 word) = rng.getRandom(g.requestId);
        require(ok, "random not ready");

        _settleGame(gameId, word);
    }

    /// @notice Internal settlement logic
    function _settleGame(uint256 gameId, uint256 word) internal {
        Game storage g = games[gameId];

        uint8 houseMove = uint8(word % 3);
        g.houseMove = houseMove;

        Outcome outcome = _outcome(g.playerMove, houseMove);
        g.outcome = outcome;
        g.settled = true;
        g.resolvedAt = uint40(block.timestamp);

        // Remove from unsettled games list
        _removeUnsettledGame(gameId);

        uint256 fee = (g.bet * FEE_BPS) / BPS_DENOM;
        uint256 payoutToPlayer = 0;

        if (outcome == Outcome.Tie) {
            uint256 houseTake = g.bet / 2; // 50%
            uint256 feeToStakers = fee;    // 1%
            payoutToPlayer = g.bet - houseTake - feeToStakers;

            if (feeToStakers > 0) {
                brrr.safeTransfer(address(staking), feeToStakers);
                staking.notifyRewardAmountBRRR(feeToStakers);
            }
            if (payoutToPlayer > 0) {
                brrr.safeTransfer(g.player, payoutToPlayer);
            }
        } else if (outcome == Outcome.PlayerWin) {
            payoutToPlayer = (g.bet * 2) - fee;

            if (fee > 0) {
                brrr.safeTransfer(address(staking), fee);
                staking.notifyRewardAmountBRRR(fee);
            }

            brrr.safeTransfer(g.player, payoutToPlayer);
        } else if (outcome == Outcome.HouseWin) {
            if (fee > 0) {
                brrr.safeTransfer(address(staking), fee);
                staking.notifyRewardAmountBRRR(fee);
            }
            payoutToPlayer = 0;
        } else {
            revert("bad outcome");
        }

        emit GameResolved(gameId, g.player, g.playerMove, houseMove, outcome, g.bet, fee, payoutToPlayer);
    }

    /// @notice Remove game from unsettled list
    function _removeUnsettledGame(uint256 gameId) internal {
        uint256 index = gameIdToIndex[gameId];
        uint256 lastIndex = unsettledGameIds.length - 1;
        
        if (index != lastIndex) {
            uint256 lastGameId = unsettledGameIds[lastIndex];
            unsettledGameIds[index] = lastGameId;
            gameIdToIndex[lastGameId] = index;
        }
        
        unsettledGameIds.pop();
        delete gameIdToIndex[gameId];
    }

    function _outcome(uint8 p, uint8 h) internal pure returns (Outcome) {
        if (p == h) return Outcome.Tie;

        // Rock(0) beats Scissors(2)
        // Paper(1) beats Rock(0)
        // Scissors(2) beats Paper(1)
        if ((p == 0 && h == 2) || (p == 1 && h == 0) || (p == 2 && h == 1)) {
            return Outcome.PlayerWin;
        }
        return Outcome.HouseWin;
    }
}
