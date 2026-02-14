// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

contract MockRNG {
    event Requested(uint256 requestId, address consumer);

    uint256 public nextRequestId = 1;

    mapping(uint256 => address) public consumerOf;
    mapping(uint256 => uint256) public wordOf;
    mapping(uint256 => bool) public ready;

    function requestRandom(address consumer) external returns (uint256 requestId) {
        requestId = nextRequestId++;
        consumerOf[requestId] = consumer;
        emit Requested(requestId, consumer);
    }

    // IMPORTANT: store-only (no callback)
    function fulfill(address consumer, uint256 requestId, uint256 word) external {
        require(consumerOf[requestId] == consumer, "bad consumer");
        wordOf[requestId] = word;
        ready[requestId] = true;
    }

    // Match what RaffleManager expects
    function getRandom(uint256 requestId) external view returns (bool ok, uint256 word) {
        ok = ready[requestId];
        word = ok ? wordOf[requestId] : 0;
    }
}
