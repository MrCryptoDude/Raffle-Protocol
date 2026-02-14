// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

// Chainlink VRF v2.5+ (from chainlink-brownie-contracts)
import {VRFConsumerBaseV2Plus} from "@chainlink/v0.8/vrf/dev/VRFConsumerBaseV2Plus.sol";
import {IVRFCoordinatorV2Plus} from "@chainlink/v0.8/vrf/dev/interfaces/IVRFCoordinatorV2Plus.sol";
import {VRFV2PlusClient} from "@chainlink/v0.8/vrf/dev/libraries/VRFV2PlusClient.sol";

/// @notice Store-only VRF adapter:
/// - requests randomness
/// - stores randomWord on fulfillment
/// - DOES NOT call a consumer from fulfillRandomWords (prevents wedging)
contract VRFAdapter is VRFConsumerBaseV2Plus {
    IVRFCoordinatorV2Plus public immutable coordinator;

    uint256 public subId;
    bytes32 public keyHash;
    uint32 public callbackGasLimit;
    uint16 public requestConfirmations;

    uint32 public numWords;

    bytes public extraArgs;

    // requestId => fulfilled + randomWord
    mapping(uint256 => bool) public fulfilled;
    mapping(uint256 => uint256) public randomWordOf;

    event RandomRequested(
        uint256 indexed requestId,
        address indexed requester,
        uint256 indexed subId
    );
    event RandomFulfilled(uint256 indexed requestId, uint256 randomWord);

    constructor(
        address coordinator_,
        uint256 subId_,
        bytes32 keyHash_,
        uint32 callbackGasLimit_,
        uint16 requestConfirmations_
    ) VRFConsumerBaseV2Plus(coordinator_) {
        require(coordinator_ != address(0), "coord=0");
        require(subId_ != 0, "subId=0");
        require(callbackGasLimit_ != 0, "gas=0");
        require(requestConfirmations_ != 0, "conf=0");

        coordinator = IVRFCoordinatorV2Plus(coordinator_);
        subId = subId_;
        keyHash = keyHash_;
        callbackGasLimit = callbackGasLimit_;
        requestConfirmations = requestConfirmations_;

        numWords = 1;

        extraArgs = VRFV2PlusClient._argsToBytes(
            VRFV2PlusClient.ExtraArgsV1({nativePayment: false})
        );
    }

    /// @notice Same interface shape as before for your RaffleManager (consumer arg kept).
    /// IMPORTANT: no consumer allowlist needed; the subscription controls payment/authorization.
    function requestRandom(address /*consumer*/) external returns (uint256 requestId) {
        VRFV2PlusClient.RandomWordsRequest memory req = VRFV2PlusClient.RandomWordsRequest({
            keyHash: keyHash,
            subId: subId,
            requestConfirmations: requestConfirmations,
            callbackGasLimit: callbackGasLimit,
            numWords: numWords,
            extraArgs: extraArgs
        });

        requestId = coordinator.requestRandomWords(req);
        emit RandomRequested(requestId, msg.sender, subId);
    }

    /// @notice Convenience getter for consumers (RaffleManager) to avoid two calls.
    function getRandom(uint256 requestId) external view returns (bool ok, uint256 word) {
        ok = fulfilled[requestId];
        word = randomWordOf[requestId];
    }

    function fulfillRandomWords(uint256 requestId, uint256[] calldata randomWords) internal override {
        // idempotency guard (should not happen, but safe)
        if (fulfilled[requestId]) return;

        uint256 rw = randomWords[0];
        fulfilled[requestId] = true;
        randomWordOf[requestId] = rw;

        emit RandomFulfilled(requestId, rw);
    }

    /// @notice Update config. Owner-gated (inherited ConfirmedOwnerWithProposal via VRFConsumerBaseV2Plus)
    function setConfig(
        uint256 subId_,
        bytes32 keyHash_,
        uint32 callbackGasLimit_,
        uint16 requestConfirmations_,
        bool nativePayment
    ) external onlyOwner {
        require(subId_ != 0, "subId=0");
        require(callbackGasLimit_ != 0, "gas=0");
        require(requestConfirmations_ != 0, "conf=0");

        subId = subId_;
        keyHash = keyHash_;
        callbackGasLimit = callbackGasLimit_;
        requestConfirmations = requestConfirmations_;

        extraArgs = VRFV2PlusClient._argsToBytes(
            VRFV2PlusClient.ExtraArgsV1({nativePayment: nativePayment})
        );
    }

    function setNumWords(uint32 numWords_) external onlyOwner {
        require(numWords_ != 0, "numWords=0");
        numWords = numWords_;
    }
}
