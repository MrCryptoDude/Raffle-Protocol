// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "openzeppelin-contracts/contracts/access/Ownable.sol";
import {AutomationCompatibleInterface} from "./interfaces/IAutomation.sol";

/// @notice Dual-rewards staking with Chainlink Automation for automatic epoch rolling:
/// - Stake BRRR once
/// - Earn USDC rewards (from RaffleManager + GasPredictionMarket, etc.)
/// - Earn BRRR rewards (from RpsManager fees)
///
/// Epoch model per reward stream (independent):
/// - notifyRewardAmount*:
///   - if totalSupply==0 => queued
///   - if epoch active => pendingNextEpoch
///   - else startNewEpoch immediately
/// - Chainlink Automation calls performUpkeep() to roll epochs automatically
contract StakingRewards is Ownable, AutomationCompatibleInterface {
    using SafeERC20 for IERC20;

    IERC20 public immutable stakingToken; // BRRR stake token
    IERC20 public immutable usdc;         // reward token A
    IERC20 public immutable brrr;         // reward token B (BRRR rewards)

    uint256 public constant DURATION = 24 hours;

    // ===== Chainlink Automation =====
    address public automationForwarder;

    // ===== Primary distributors (kept for backwards compatibility) =====
    address public rewardsDistributorUSDC;
    address public rewardsDistributorBRRR;

    // ===== Multi-distributor allowlists =====
    mapping(address => bool) public isDistributorUSDC;
    mapping(address => bool) public isDistributorBRRR;

    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;

    // ===== User accounting (per token) =====
    mapping(address => uint256) public userRewardPerTokenPaidUSDC;
    mapping(address => uint256) public userRewardPerTokenPaidBRRR;

    mapping(address => uint256) public rewardsUSDC;
    mapping(address => uint256) public rewardsBRRR;

    // ===== Stream A: USDC =====
    uint256 public rewardRateUSDC;
    uint256 public periodFinishUSDC;
    uint256 public lastUpdateTimeUSDC;
    uint256 public rewardPerTokenStoredUSDC;

    uint256 public queuedRewardsUSDC;
    uint256 public pendingNextEpochRewardsUSDC;

    uint256 public totalCumulativeRewardsNotifiedUSDC;
    uint256 public totalCumulativeRewardsPaidUSDC;

    // ===== Stream B: BRRR =====
    uint256 public rewardRateBRRR;
    uint256 public periodFinishBRRR;
    uint256 public lastUpdateTimeBRRR;
    uint256 public rewardPerTokenStoredBRRR;

    uint256 public queuedRewardsBRRR;
    uint256 public pendingNextEpochRewardsBRRR;

    uint256 public totalCumulativeRewardsNotifiedBRRR;
    uint256 public totalCumulativeRewardsPaidBRRR;

    // ===== Events =====
    event AutomationForwarderSet(address indexed forwarder);
    event RewardsDistributorSetUSDC(address indexed distributor);
    event RewardsDistributorSetBRRR(address indexed distributor);

    event USDCDistributorAllowed(address indexed distributor, bool allowed);
    event BRRRDistributorAllowed(address indexed distributor, bool allowed);

    event RewardNotifiedUSDC(uint256 amount, uint256 epochStart, uint256 epochFinish, uint256 rewardRate);
    event RewardQueuedUSDC(uint256 amount);
    event RewardPendingNextEpochUSDC(uint256 amount);

    event RewardNotifiedBRRR(uint256 amount, uint256 epochStart, uint256 epochFinish, uint256 rewardRate);
    event RewardQueuedBRRR(uint256 amount);
    event RewardPendingNextEpochBRRR(uint256 amount);

    event Staked(address indexed user, uint256 amount);
    event Withdrawn(address indexed user, uint256 amount);
    event RewardPaid(address indexed user, uint256 usdcReward, uint256 brrrReward);
    event EpochRolledByAutomation(bool usdcRolled, bool brrrRolled);

    constructor(address _stakingToken, address _usdc, address _brrr, address _owner) Ownable(_owner) {
        require(_stakingToken != address(0), "stake=0");
        require(_usdc != address(0), "usdc=0");
        require(_brrr != address(0), "brrr=0");

        stakingToken = IERC20(_stakingToken);
        usdc = IERC20(_usdc);
        brrr = IERC20(_brrr);
    }

    modifier onlyDistributorUSDC() {
        require(isDistributorUSDC[msg.sender], "NOT_DIST_USDC");
        _;
    }

    modifier onlyDistributorBRRR() {
        require(isDistributorBRRR[msg.sender], "NOT_DIST_BRRR");
        _;
    }

    modifier onlyAutomationForwarder() {
        require(msg.sender == automationForwarder, "NOT_FORWARDER");
        _;
    }

    modifier updateReward(address account) {
        // USDC stream
        rewardPerTokenStoredUSDC = rewardPerTokenUSDC();
        lastUpdateTimeUSDC = lastTimeRewardApplicableUSDC();

        // BRRR stream
        rewardPerTokenStoredBRRR = rewardPerTokenBRRR();
        lastUpdateTimeBRRR = lastTimeRewardApplicableBRRR();

        if (account != address(0)) {
            rewardsUSDC[account] = earnedUSDC(account);
            userRewardPerTokenPaidUSDC[account] = rewardPerTokenStoredUSDC;

            rewardsBRRR[account] = earnedBRRR(account);
            userRewardPerTokenPaidBRRR[account] = rewardPerTokenStoredBRRR;
        }
        _;
    }

    // ===== Admin =====

    /// @notice Set the Chainlink Automation forwarder address
    function setAutomationForwarder(address forwarder) external onlyOwner {
        automationForwarder = forwarder;
        emit AutomationForwarderSet(forwarder);
    }

    /// @notice Sets the *primary* distributor (kept for backwards compatibility),
    ///         and also enables it in the allowlist.
    function setRewardsDistributorUSDC(address distributor) external onlyOwner {
        require(distributor != address(0), "dist=0");
        rewardsDistributorUSDC = distributor;
        if (!isDistributorUSDC[distributor]) {
            isDistributorUSDC[distributor] = true;
            emit USDCDistributorAllowed(distributor, true);
        }
        emit RewardsDistributorSetUSDC(distributor);
    }

    /// @notice Sets the *primary* distributor (kept for backwards compatibility),
    ///         and also enables it in the allowlist.
    function setRewardsDistributorBRRR(address distributor) external onlyOwner {
        require(distributor != address(0), "dist=0");
        rewardsDistributorBRRR = distributor;
        if (!isDistributorBRRR[distributor]) {
            isDistributorBRRR[distributor] = true;
            emit BRRRDistributorAllowed(distributor, true);
        }
        emit RewardsDistributorSetBRRR(distributor);
    }

    /// @notice Allow or revoke a USDC distributor (RaffleManager, GasPredictionMarket, etc.)
    function setUSDCDistributor(address distributor, bool allowed) external onlyOwner {
        require(distributor != address(0), "dist=0");
        isDistributorUSDC[distributor] = allowed;
        emit USDCDistributorAllowed(distributor, allowed);
    }

    /// @notice Allow or revoke a BRRR distributor (RpsManager, etc.)
    function setBRRRDistributor(address distributor, bool allowed) external onlyOwner {
        require(distributor != address(0), "dist=0");
        isDistributorBRRR[distributor] = allowed;
        emit BRRRDistributorAllowed(distributor, allowed);
    }

    // ===== Chainlink Automation =====

    /// @notice Called by Chainlink Automation to check if epoch rolling is needed
    /// @dev Returns true if either USDC or BRRR epoch has ended and there are rewards to distribute
    function checkUpkeep(bytes calldata) external view override returns (bool upkeepNeeded, bytes memory performData) {
        bool usdcNeedsRoll = _needsRollUSDC();
        bool brrrNeedsRoll = _needsRollBRRR();
        
        upkeepNeeded = usdcNeedsRoll || brrrNeedsRoll;
        performData = abi.encode(usdcNeedsRoll, brrrNeedsRoll);
    }

    /// @notice Called by Chainlink Automation to roll epochs
    function performUpkeep(bytes calldata performData) external override onlyAutomationForwarder updateReward(address(0)) {
        (bool usdcNeedsRoll, bool brrrNeedsRoll) = abi.decode(performData, (bool, bool));
        
        bool usdcRolled = false;
        bool brrrRolled = false;
        
        if (usdcNeedsRoll && _needsRollUSDC()) {
            _rollEpochIfReadyUSDC();
            usdcRolled = true;
        }
        
        if (brrrNeedsRoll && _needsRollBRRR()) {
            _rollEpochIfReadyBRRR();
            brrrRolled = true;
        }
        
        emit EpochRolledByAutomation(usdcRolled, brrrRolled);
    }

    /// @notice Check if USDC epoch needs to be rolled
    function _needsRollUSDC() internal view returns (bool) {
        if (totalSupply == 0) return false;
        if (block.timestamp < periodFinishUSDC) return false;
        return (queuedRewardsUSDC > 0 || pendingNextEpochRewardsUSDC > 0);
    }

    /// @notice Check if BRRR epoch needs to be rolled
    function _needsRollBRRR() internal view returns (bool) {
        if (totalSupply == 0) return false;
        if (block.timestamp < periodFinishBRRR) return false;
        return (queuedRewardsBRRR > 0 || pendingNextEpochRewardsBRRR > 0);
    }

    // ===== Views: USDC =====
    function lastTimeRewardApplicableUSDC() public view returns (uint256) {
        return block.timestamp < periodFinishUSDC ? block.timestamp : periodFinishUSDC;
    }

    function rewardPerTokenUSDC() public view returns (uint256) {
        if (totalSupply == 0) return rewardPerTokenStoredUSDC;
        uint256 timeDelta = lastTimeRewardApplicableUSDC() - lastUpdateTimeUSDC;
        return rewardPerTokenStoredUSDC + ((timeDelta * rewardRateUSDC * 1e18) / totalSupply);
    }

    function earnedUSDC(address account) public view returns (uint256) {
        uint256 perTokenDelta = rewardPerTokenUSDC() - userRewardPerTokenPaidUSDC[account];
        return rewardsUSDC[account] + ((balanceOf[account] * perTokenDelta) / 1e18);
    }

    function getRewardForCurrentEpochUSDC() external view returns (uint256) {
        if (periodFinishUSDC == 0 || rewardRateUSDC == 0) return 0;
        return rewardRateUSDC * DURATION;
    }

    function epochEndsAtUSDC() external view returns (uint256) {
        return periodFinishUSDC;
    }

    // ===== Views: BRRR =====
    function lastTimeRewardApplicableBRRR() public view returns (uint256) {
        return block.timestamp < periodFinishBRRR ? block.timestamp : periodFinishBRRR;
    }

    function rewardPerTokenBRRR() public view returns (uint256) {
        if (totalSupply == 0) return rewardPerTokenStoredBRRR;
        uint256 timeDelta = lastTimeRewardApplicableBRRR() - lastUpdateTimeBRRR;
        return rewardPerTokenStoredBRRR + ((timeDelta * rewardRateBRRR * 1e18) / totalSupply);
    }

    function earnedBRRR(address account) public view returns (uint256) {
        uint256 perTokenDelta = rewardPerTokenBRRR() - userRewardPerTokenPaidBRRR[account];
        return rewardsBRRR[account] + ((balanceOf[account] * perTokenDelta) / 1e18);
    }

    function getRewardForCurrentEpochBRRR() external view returns (uint256) {
        if (periodFinishBRRR == 0 || rewardRateBRRR == 0) return 0;
        return rewardRateBRRR * DURATION;
    }

    function epochEndsAtBRRR() external view returns (uint256) {
        return periodFinishBRRR;
    }

    // ===== Notify rewards (called by allowed distributors) =====
    function notifyRewardAmountUSDC(uint256 amount) external onlyDistributorUSDC updateReward(address(0)) {
        require(amount > 0, "ZERO_AMOUNT");
        totalCumulativeRewardsNotifiedUSDC += amount;

        if (totalSupply == 0) {
            queuedRewardsUSDC += amount;
            emit RewardQueuedUSDC(amount);
            return;
        }

        if (block.timestamp < periodFinishUSDC) {
            pendingNextEpochRewardsUSDC += amount;
            emit RewardPendingNextEpochUSDC(amount);
            return;
        }

        _startNewEpochUSDC(amount);
    }

    function notifyRewardAmountBRRR(uint256 amount) external onlyDistributorBRRR updateReward(address(0)) {
        require(amount > 0, "ZERO_AMOUNT");
        totalCumulativeRewardsNotifiedBRRR += amount;

        if (totalSupply == 0) {
            queuedRewardsBRRR += amount;
            emit RewardQueuedBRRR(amount);
            return;
        }

        if (block.timestamp < periodFinishBRRR) {
            pendingNextEpochRewardsBRRR += amount;
            emit RewardPendingNextEpochBRRR(amount);
            return;
        }

        _startNewEpochBRRR(amount);
    }

    /// @notice Permissionless liveness; rolls both reward streams if ready.
    /// @dev Can still be called manually, but Chainlink Automation handles this automatically
    function rollEpochIfReady() external updateReward(address(0)) {
        _rollEpochIfReadyUSDC();
        _rollEpochIfReadyBRRR();
    }

    // ===== Stake / Withdraw / Claim =====
    function stake(uint256 amount) external updateReward(msg.sender) {
        require(amount > 0, "ZERO_STAKE");

        totalSupply += amount;
        balanceOf[msg.sender] += amount;

        stakingToken.safeTransferFrom(msg.sender, address(this), amount);

        _rollEpochIfReadyUSDC();
        _rollEpochIfReadyBRRR();

        emit Staked(msg.sender, amount);
    }

    function withdraw(uint256 amount) external updateReward(msg.sender) {
        require(amount > 0, "ZERO_WITHDRAW");
        require(balanceOf[msg.sender] >= amount, "INSUFFICIENT_STAKE");

        totalSupply -= amount;
        balanceOf[msg.sender] -= amount;

        stakingToken.safeTransfer(msg.sender, amount);

        _rollEpochIfReadyUSDC();
        _rollEpochIfReadyBRRR();

        emit Withdrawn(msg.sender, amount);
    }

    function claim() external updateReward(msg.sender) {
        uint256 u = rewardsUSDC[msg.sender];
        uint256 b = rewardsBRRR[msg.sender];

        if (u == 0 && b == 0) {
            _rollEpochIfReadyUSDC();
            _rollEpochIfReadyBRRR();
            return;
        }

        rewardsUSDC[msg.sender] = 0;
        rewardsBRRR[msg.sender] = 0;

        if (u > 0) {
            totalCumulativeRewardsPaidUSDC += u;
            usdc.safeTransfer(msg.sender, u);
        }

        if (b > 0) {
            totalCumulativeRewardsPaidBRRR += b;
            brrr.safeTransfer(msg.sender, b);
        }

        _rollEpochIfReadyUSDC();
        _rollEpochIfReadyBRRR();

        emit RewardPaid(msg.sender, u, b);
    }

    // ===== Internals: epoch control =====
    function _rollEpochIfReadyUSDC() internal {
        if (block.timestamp < periodFinishUSDC) return;
        if (totalSupply == 0) return;

        uint256 amount = 0;
        if (queuedRewardsUSDC > 0) {
            amount += queuedRewardsUSDC;
            queuedRewardsUSDC = 0;
        }
        if (pendingNextEpochRewardsUSDC > 0) {
            amount += pendingNextEpochRewardsUSDC;
            pendingNextEpochRewardsUSDC = 0;
        }
        if (amount > 0) _startNewEpochUSDC(amount);
    }

    function _startNewEpochUSDC(uint256 amount) internal {
        if (queuedRewardsUSDC > 0) {
            amount += queuedRewardsUSDC;
            queuedRewardsUSDC = 0;
        }
        if (pendingNextEpochRewardsUSDC > 0) {
            amount += pendingNextEpochRewardsUSDC;
            pendingNextEpochRewardsUSDC = 0;
        }

        require(amount > 0, "NO_REWARDS");
        rewardRateUSDC = amount / DURATION;
        require(rewardRateUSDC > 0, "RATE_ZERO");

        lastUpdateTimeUSDC = block.timestamp;
        periodFinishUSDC = block.timestamp + DURATION;

        emit RewardNotifiedUSDC(amount, block.timestamp, periodFinishUSDC, rewardRateUSDC);
    }

    function _rollEpochIfReadyBRRR() internal {
        if (block.timestamp < periodFinishBRRR) return;
        if (totalSupply == 0) return;

        uint256 amount = 0;
        if (queuedRewardsBRRR > 0) {
            amount += queuedRewardsBRRR;
            queuedRewardsBRRR = 0;
        }
        if (pendingNextEpochRewardsBRRR > 0) {
            amount += pendingNextEpochRewardsBRRR;
            pendingNextEpochRewardsBRRR = 0;
        }
        if (amount > 0) _startNewEpochBRRR(amount);
    }

    function _startNewEpochBRRR(uint256 amount) internal {
        if (queuedRewardsBRRR > 0) {
            amount += queuedRewardsBRRR;
            queuedRewardsBRRR = 0;
        }
        if (pendingNextEpochRewardsBRRR > 0) {
            amount += pendingNextEpochRewardsBRRR;
            pendingNextEpochRewardsBRRR = 0;
        }

        require(amount > 0, "NO_REWARDS");
        rewardRateBRRR = amount / DURATION;
        require(rewardRateBRRR > 0, "RATE_ZERO");

        lastUpdateTimeBRRR = block.timestamp;
        periodFinishBRRR = block.timestamp + DURATION;

        emit RewardNotifiedBRRR(amount, block.timestamp, periodFinishBRRR, rewardRateBRRR);
    }
}
