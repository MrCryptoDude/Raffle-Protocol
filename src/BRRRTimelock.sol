// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {TimelockController} from "openzeppelin-contracts/contracts/governance/TimelockController.sol";

contract BRRRTimelock is TimelockController {
    constructor(
        uint256 minDelaySeconds,
        address[] memory proposers,
        address[] memory executors,
        address admin
    ) TimelockController(minDelaySeconds, proposers, executors, admin) {}
}
