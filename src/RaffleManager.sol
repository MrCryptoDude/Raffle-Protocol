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

contract RaffleManager is ReentrancyGuard, Ownable, AutomationCompatibleInterface {
    using SafeERC20 for IERC20;

    enum RaffleType {
        Small,
        Medium,
        Large,
        Mega
    }

    struct RoundData {
        uint256 deposited; // USDC 6d
        uint32 totalTickets;
        bool drawing;
        bool settled;
        uint256 requestId;
        address[] buyers;
        uint32[] ticketEnds;
    }

    struct Result {
        uint256 roundId;
        uint256 requestId;
        address w1;
        address w2;
        address w3;
        uint256 p1;
        uint256 p2;
        uint256 p3;
        uint256 runnerEach;
        uint256 winnersTotal;
        uint256 stakersPaid;
        uint256 timestamp;
    }

    struct Cfg {
        uint32 maxTickets;
        uint8 winnersTotal;
        uint16 bps1;
        uint16 bps2;
        uint16 bps3;
        uint16 bpsStakers; // 500 = 5%
        uint256 targetPot;
        uint256 ticketPrice;
    }

    struct RevealInfo {
        uint8 rTypeU8;
        uint256 roundId;
        uint256 amount;
        uint256 timestamp;
    }

    IERC20 public immutable usdc;
    StakingRewards public immutable staking;
    IRNG public rng;

    // ===== Chainlink Automation =====
    address public automationForwarder;

    mapping(RaffleType => Cfg) public cfg;
    mapping(RaffleType => uint256) public currentRoundId;

    mapping(RaffleType => mapping(uint256 => RoundData)) internal _rounds;
    mapping(RaffleType => uint256) public settleCursor;

    mapping(address => uint256) public winnings;
    mapping(address => uint256) public refunds;

    mapping(RaffleType => mapping(uint256 => mapping(address => uint256))) public spentOf;

    mapping(RaffleType => mapping(uint256 => bool)) public cancelled;
    mapping(RaffleType => uint256) public lastCancelledRoundId;

    mapping(RaffleType => uint256) public historyCount;
    mapping(RaffleType => mapping(uint256 => Result)) public results;

    mapping(address => RevealInfo) public lastReveal;

    event AutomationForwarderSet(address indexed forwarder);
    event Deposited(
        RaffleType indexed rType,
        uint256 indexed roundId,
        address indexed user,
        uint256 tickets,
        uint256 amount
    );
    event DrawRequested(RaffleType indexed rType, uint256 indexed roundId, uint256 requestId);
    event RoundOpened(RaffleType indexed rType, uint256 indexed roundId);

    event Finalized(
        RaffleType indexed rType,
        uint256 indexed roundId,
        uint256 requestId,
        address w1,
        address w2,
        address w3,
        uint256 p1,
        uint256 p2,
        uint256 p3,
        uint256 runnerEach,
        uint256 winnersTotal,
        uint256 stakersPaid
    );

    event Revealed(address indexed user, uint8 indexed rTypeU8, uint256 indexed roundId, uint256 amount);
    event Claimed(address indexed user, uint256 winningsPaid, uint256 refundsPaid, uint256 totalPaid);

    event RoundCancelled(RaffleType indexed rType, uint256 indexed roundId);
    event RefundedHarvested(RaffleType indexed rType, uint256 indexed roundId, address indexed user, uint256 amount);
    event RoundSettledByAutomation(RaffleType indexed rType, uint256 indexed roundId);

    constructor(address usdc_, address staking_, address rng_, address owner_) Ownable(owner_) {
        usdc = IERC20(usdc_);
        staking = StakingRewards(staking_);
        rng = IRNG(rng_);

        uint256 tp = 10 * 1e6;

        cfg[RaffleType.Small] = Cfg({
            maxTickets: 100,
            winnersTotal: 3,
            bps1: 5200,
            bps2: 3100,
            bps3: 1200,
            bpsStakers: 500,
            targetPot: 1000 * 1e6,
            ticketPrice: tp
        });

        cfg[RaffleType.Medium] = Cfg({
            maxTickets: 1000,
            winnersTotal: 10,
            bps1: 4800,
            bps2: 2800,
            bps3: 1400,
            bpsStakers: 500,
            targetPot: 10000 * 1e6,
            ticketPrice: tp
        });

        cfg[RaffleType.Large] = Cfg({
            maxTickets: 10000,
            winnersTotal: 25,
            bps1: 4500,
            bps2: 2700,
            bps3: 1800,
            bpsStakers: 500,
            targetPot: 100000 * 1e6,
            ticketPrice: tp
        });

        cfg[RaffleType.Mega] = Cfg({
            maxTickets: 100000,
            winnersTotal: 50,
            bps1: 4000,
            bps2: 2200,
            bps3: 1300,
            bpsStakers: 500,
            targetPot: 1000000 * 1e6,
            ticketPrice: tp
        });

        _openNewRound(RaffleType.Small);
        _openNewRound(RaffleType.Medium);
        _openNewRound(RaffleType.Large);
        _openNewRound(RaffleType.Mega);

        settleCursor[RaffleType.Small] = 1;
        settleCursor[RaffleType.Medium] = 1;
        settleCursor[RaffleType.Large] = 1;
        settleCursor[RaffleType.Mega] = 1;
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
    }

    // ===== Chainlink Automation =====

    /// @notice Called by Chainlink Automation to check if any round needs settlement
    /// @dev Checks all 4 raffle types for rounds that are ready to settle
    function checkUpkeep(bytes calldata) external view override returns (bool upkeepNeeded, bytes memory performData) {
        // Check each raffle type
        for (uint8 i = 0; i < 4; i++) {
            RaffleType rType = RaffleType(i);
            (bool needsSettle, uint256 roundId) = _checkRoundNeedsSettle(rType);
            if (needsSettle) {
                return (true, abi.encode(i, roundId));
            }
        }
        return (false, "");
    }

    /// @notice Called by Chainlink Automation to settle a round
    function performUpkeep(bytes calldata performData) external override onlyAutomationForwarder nonReentrant {
        (uint8 rTypeU8, uint256 roundId) = abi.decode(performData, (uint8, uint256));
        RaffleType rType = RaffleType(rTypeU8);

        // Verify the round still needs settling
        (bool needsSettle,) = _checkRoundNeedsSettle(rType);
        require(needsSettle, "Round not ready");

        // Get the round data
        RoundData storage r = _rounds[rType][roundId];
        require(r.drawing && !r.settled && !cancelled[rType][roundId], "Invalid round state");

        uint256 reqId = r.requestId;
        require(reqId != 0, "No request");

        (bool ok, uint256 seed) = rng.getRandom(reqId);
        require(ok, "Random not ready");

        // Settle the round
        _settleRound(rType, roundId, reqId, seed);

        r.settled = true;
        settleCursor[rType] = roundId + 1;

        emit RoundSettledByAutomation(rType, roundId);
    }

    /// @notice Check if a specific raffle type has a round ready to settle
    function _checkRoundNeedsSettle(RaffleType rType) internal view returns (bool needsSettle, uint256 roundId) {
        uint256 cursor = settleCursor[rType];
        RoundData storage r = _rounds[rType][cursor];

        // Must be drawing, not settled, not cancelled
        if (!r.drawing || r.settled || cancelled[rType][cursor]) {
            return (false, 0);
        }

        // Must have a VRF request
        uint256 reqId = r.requestId;
        if (reqId == 0) {
            return (false, 0);
        }

        // Check if randomness is ready
        (bool ok,) = rng.getRandom(reqId);
        if (!ok) {
            return (false, 0);
        }

        return (true, cursor);
    }

    // ===== Views =====

    function getRoundInfo(uint8 rTypeU8)
        external
        view
        returns (
            uint256 roundId,
            uint256 targetPot,
            uint256 deposited,
            uint32 totalTickets,
            bool drawing,
            uint256 requestId
        )
    {
        RaffleType rType = RaffleType(rTypeU8);
        uint256 rid = currentRoundId[rType];
        RoundData storage r = _rounds[rType][rid];
        Cfg storage c = cfg[rType];
        return (rid, c.targetPot, r.deposited, r.totalTickets, r.drawing, r.requestId);
    }

    function getHistory(uint8 rTypeU8, uint256 start, uint256 count) external view returns (Result[] memory out) {
        RaffleType rType = RaffleType(rTypeU8);
        uint256 n = historyCount[rType];

        if (start >= n) return new Result[](0);

        uint256 end = start + count;
        if (end > n) end = n;

        out = new Result[](end - start);
        uint256 j = 0;
        for (uint256 i = start; i < end; i++) {
            out[j++] = results[rType][i];
        }
    }

    function revealableRound(uint8 rTypeU8, address user) external view returns (bool ok, uint256 roundId) {
        RaffleType rType = RaffleType(rTypeU8);
        uint256 rid = _normalizedCursor(rType);
        RoundData storage r = _rounds[rType][rid];

        if (!r.drawing || r.settled) return (false, 0);
        if (spentOf[rType][rid][user] == 0) return (false, 0);
        if (cancelled[rType][rid]) return (false, 0);

        uint256 reqId = r.requestId;
        if (reqId == 0) return (false, 0);

        (bool rndOk, uint256 seed) = rng.getRandom(reqId);
        if (!rndOk) return (false, 0);

        uint256 expectedWin = _expectedWinAmount(rType, rid, seed, user);
        if (expectedWin == 0) return (false, 0);

        return (true, rid);
    }

    function previewWin(uint8 rTypeU8, address user) external view returns (bool ready, uint256 roundId, uint256 amount) {
        RaffleType rType = RaffleType(rTypeU8);
        uint256 rid = _normalizedCursor(rType);
        RoundData storage r = _rounds[rType][rid];

        if (!r.drawing || r.settled) return (false, 0, 0);
        if (cancelled[rType][rid]) return (false, rid, 0);
        if (spentOf[rType][rid][user] == 0) return (false, rid, 0);

        uint256 reqId = r.requestId;
        if (reqId == 0) return (false, rid, 0);

        (bool ok, uint256 seed) = rng.getRandom(reqId);
        if (!ok) return (false, rid, 0);

        uint256 win = _expectedWinAmount(rType, rid, seed, user);
        return (true, rid, win);
    }

    // ===== User Actions =====

    function deposit(uint8 rTypeU8, uint256 tickets) external nonReentrant {
        RaffleType rType = RaffleType(rTypeU8);
        require(tickets > 0, "tickets=0");

        _harvestRefundIfCancelledLatest(rType, msg.sender);

        uint256 rid = currentRoundId[rType];
        RoundData storage r = _rounds[rType][rid];
        Cfg storage c = cfg[rType];

        require(!r.drawing, "settling");
        require(uint256(r.totalTickets) + tickets <= uint256(c.maxTickets), "exceeds max tickets");

        uint256 amount = tickets * c.ticketPrice;
        require(r.deposited + amount <= c.targetPot, "overfill");

        usdc.safeTransferFrom(msg.sender, address(this), amount);

        spentOf[rType][rid][msg.sender] += amount;

        uint32 startIdx = r.totalTickets;
        uint32 endIdx = startIdx + uint32(tickets) - 1;

        r.buyers.push(msg.sender);
        r.ticketEnds.push(endIdx);

        r.totalTickets = endIdx + 1;
        r.deposited += amount;

        emit Deposited(rType, rid, msg.sender, tickets, amount);

        if (r.deposited == c.targetPot) {
            r.drawing = true;

            uint256 reqId = rng.requestRandom(address(this));
            r.requestId = reqId;

            emit DrawRequested(rType, rid, reqId);

            _openNewRound(rType);
        }
    }

    function poke(uint8 rTypeU8) external nonReentrant {
        RaffleType rType = RaffleType(rTypeU8);
        _advanceCursorOverSettledOrCancelled(rType, 10);
    }

    /// @notice Manual reveal (kept for backwards compatibility, but Automation handles this now)
    function reveal(uint8 rTypeU8) external nonReentrant {
        RaffleType rType = RaffleType(rTypeU8);

        _advanceCursorOverSettledOrCancelled(rType, 10);

        uint256 rid = settleCursor[rType];
        RoundData storage r = _rounds[rType][rid];

        require(r.drawing, "not drawing");
        require(!r.settled, "already settled");
        require(!cancelled[rType][rid], "cancelled");
        require(spentOf[rType][rid][msg.sender] > 0, "not participant");

        uint256 reqId = r.requestId;
        require(reqId != 0, "no request");

        (bool ok, uint256 seed) = rng.getRandom(reqId);
        require(ok, "random not ready");

        uint256 expectedWin = _expectedWinAmount(rType, rid, seed, msg.sender);
        require(expectedWin > 0, "not winner");

        _settleRound(rType, rid, reqId, seed);

        r.settled = true;
        settleCursor[rType] = rid + 1;

        lastReveal[msg.sender] = RevealInfo({rTypeU8: rTypeU8, roundId: rid, amount: expectedWin, timestamp: block.timestamp});

        emit Revealed(msg.sender, rTypeU8, rid, expectedWin);
    }

    function claim() external nonReentrant {
        _harvestRefundIfCancelledLatest(RaffleType.Small, msg.sender);
        _harvestRefundIfCancelledLatest(RaffleType.Medium, msg.sender);
        _harvestRefundIfCancelledLatest(RaffleType.Large, msg.sender);
        _harvestRefundIfCancelledLatest(RaffleType.Mega, msg.sender);

        uint256 w = winnings[msg.sender];
        uint256 rf = refunds[msg.sender];
        uint256 total = w + rf;
        require(total > 0, "nothing to claim");

        winnings[msg.sender] = 0;
        refunds[msg.sender] = 0;

        usdc.safeTransfer(msg.sender, total);
        emit Claimed(msg.sender, w, rf, total);
    }

    function harvestRefund(uint8 rTypeU8, uint256 roundId) external nonReentrant {
        RaffleType rType = RaffleType(rTypeU8);
        require(cancelled[rType][roundId], "not cancelled");

        uint256 amt = spentOf[rType][roundId][msg.sender];
        require(amt > 0, "no refund");

        spentOf[rType][roundId][msg.sender] = 0;
        refunds[msg.sender] += amt;

        emit RefundedHarvested(rType, roundId, msg.sender, amt);
    }

    // ===== Internal Helpers =====

    function _harvestRefundIfCancelledLatest(RaffleType rType, address user) internal {
        uint256 rid = lastCancelledRoundId[rType];
        if (rid == 0) return;
        if (!cancelled[rType][rid]) return;

        uint256 amt = spentOf[rType][rid][user];
        if (amt == 0) return;

        spentOf[rType][rid][user] = 0;
        refunds[user] += amt;

        emit RefundedHarvested(rType, rid, user, amt);
    }

    function forceReset(uint8 rTypeU8) external onlyOwner nonReentrant {
        RaffleType rType = RaffleType(rTypeU8);
        uint256 rid = currentRoundId[rType];

        cancelled[rType][rid] = true;
        lastCancelledRoundId[rType] = rid;
        emit RoundCancelled(rType, rid);

        _openNewRound(rType);
    }

    function forceResetRound(uint8 rTypeU8, uint256 roundId) external onlyOwner nonReentrant {
        RaffleType rType = RaffleType(rTypeU8);
        cancelled[rType][roundId] = true;
        lastCancelledRoundId[rType] = roundId;
        emit RoundCancelled(rType, roundId);
    }

    function _openNewRound(RaffleType rType) internal {
        uint256 next = currentRoundId[rType] + 1;
        if (currentRoundId[rType] == 0) next = 1;

        currentRoundId[rType] = next;
        emit RoundOpened(rType, next);
    }

    function _advanceCursorOverSettledOrCancelled(RaffleType rType, uint256 maxSteps) internal {
        uint256 cur = settleCursor[rType];
        for (uint256 i = 0; i < maxSteps; i++) {
            RoundData storage rr = _rounds[rType][cur];
            if (rr.settled || cancelled[rType][cur]) {
                rr.settled = true;
                cur = cur + 1;
                continue;
            }
            break;
        }
        settleCursor[rType] = cur;
    }

    function _normalizedCursor(RaffleType rType) internal view returns (uint256) {
        uint256 cur = settleCursor[rType];
        for (uint256 i = 0; i < 10; i++) {
            RoundData storage rr = _rounds[rType][cur];
            if (rr.settled || cancelled[rType][cur]) {
                cur = cur + 1;
                continue;
            }
            break;
        }
        return cur;
    }

    struct Payouts {
        uint256 p1;
        uint256 p2;
        uint256 p3;
        uint256 stakersBase;
        uint256 eachRunner;
        uint256 dust;
    }

    function _computePayouts(uint256 pot, Cfg memory c) internal pure returns (Payouts memory o) {
        o.p1 = (pot * c.bps1) / 10000;
        o.p2 = (pot * c.bps2) / 10000;
        o.p3 = (pot * c.bps3) / 10000;
        o.stakersBase = (pot * c.bpsStakers) / 10000;

        uint256 allocated = o.p1 + o.p2 + o.p3 + o.stakersBase;
        uint256 remaining = pot - allocated;

        uint256 runnerCount = c.winnersTotal > 3 ? uint256(c.winnersTotal - 3) : 0;
        if (runnerCount == 0) {
            o.eachRunner = 0;
            o.dust = remaining;
        } else {
            o.eachRunner = remaining / runnerCount;
            o.dust = remaining - (o.eachRunner * runnerCount);
        }
    }

    function _settleRound(RaffleType rType, uint256 rid, uint256 reqId, uint256 seed) internal {
        RoundData storage r = _rounds[rType][rid];
        Cfg memory c = cfg[rType];

        require(r.totalTickets > 0, "no tickets");
        require(uint256(r.totalTickets) >= uint256(c.winnersTotal), "not enough tickets");

        Payouts memory pay = _computePayouts(c.targetPot, c);

        uint32[] memory picks = _pickUniqueTickets(seed, r.totalTickets, c.winnersTotal);

        address w1 = _ownerOfTicket(r, picks[0]);
        address w2 = _ownerOfTicket(r, picks[1]);
        address w3 = _ownerOfTicket(r, picks[2]);

        winnings[w1] += pay.p1;
        winnings[w2] += pay.p2;
        winnings[w3] += pay.p3;

        if (c.winnersTotal > 3 && pay.eachRunner > 0) {
            for (uint256 i = 3; i < c.winnersTotal; i++) {
                address rw = _ownerOfTicket(r, picks[i]);
                winnings[rw] += pay.eachRunner;
            }
        }

        uint256 toStakers = pay.stakersBase + pay.dust;
        if (toStakers > 0) {
            usdc.safeTransfer(address(staking), toStakers);
            staking.notifyRewardAmountUSDC(toStakers);
        }

        uint256 idx = historyCount[rType];
        historyCount[rType] = idx + 1;

        results[rType][idx] = Result({
            roundId: rid,
            requestId: reqId,
            w1: w1,
            w2: w2,
            w3: w3,
            p1: pay.p1,
            p2: pay.p2,
            p3: pay.p3,
            runnerEach: pay.eachRunner,
            winnersTotal: c.winnersTotal,
            stakersPaid: toStakers,
            timestamp: block.timestamp
        });

        emit Finalized(rType, rid, reqId, w1, w2, w3, pay.p1, pay.p2, pay.p3, pay.eachRunner, c.winnersTotal, toStakers);
    }

    function _expectedWinAmount(RaffleType rType, uint256 rid, uint256 seed, address user) internal view returns (uint256 win) {
        RoundData storage r = _rounds[rType][rid];
        Cfg memory c = cfg[rType];

        if (r.totalTickets == 0) return 0;
        if (uint256(r.totalTickets) < uint256(c.winnersTotal)) return 0;

        Payouts memory pay = _computePayouts(c.targetPot, c);
        uint32[] memory picks = _pickUniqueTickets(seed, r.totalTickets, c.winnersTotal);

        if (_ownerOfTicket(r, picks[0]) == user) win += pay.p1;
        if (_ownerOfTicket(r, picks[1]) == user) win += pay.p2;
        if (_ownerOfTicket(r, picks[2]) == user) win += pay.p3;

        if (c.winnersTotal > 3 && pay.eachRunner > 0) {
            for (uint256 i = 3; i < c.winnersTotal; i++) {
                if (_ownerOfTicket(r, picks[i]) == user) win += pay.eachRunner;
            }
        }
    }

    function _pickUniqueTickets(uint256 seed, uint32 totalTickets, uint8 k) internal pure returns (uint32[] memory out) {
        out = new uint32[](k);

        for (uint256 i = 0; i < k; i++) {
            uint256 nonce = 0;
            while (true) {
                uint32 t = uint32(uint256(keccak256(abi.encode(seed, i, nonce))) % uint256(totalTickets));

                bool used = false;
                for (uint256 j = 0; j < i; j++) {
                    if (out[j] == t) {
                        used = true;
                        break;
                    }
                }
                if (!used) {
                    out[i] = t;
                    break;
                }
                nonce++;
            }
        }
    }

    function _ownerOfTicket(RoundData storage r, uint32 ticket) internal view returns (address) {
        uint256 len = r.ticketEnds.length;
        require(len > 0, "no purchases");

        uint256 lo = 0;
        uint256 hi = len - 1;
        while (lo < hi) {
            uint256 mid = (lo + hi) / 2;
            if (ticket <= r.ticketEnds[mid]) hi = mid;
            else lo = mid + 1;
        }
        return r.buyers[lo];
    }
}
