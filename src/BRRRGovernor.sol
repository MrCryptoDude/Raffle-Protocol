// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Governor} from "openzeppelin-contracts/contracts/governance/Governor.sol";
import {GovernorSettings} from "openzeppelin-contracts/contracts/governance/extensions/GovernorSettings.sol";
import {GovernorCountingSimple} from "openzeppelin-contracts/contracts/governance/extensions/GovernorCountingSimple.sol";
import {GovernorVotes} from "openzeppelin-contracts/contracts/governance/extensions/GovernorVotes.sol";
import {GovernorVotesQuorumFraction} from "openzeppelin-contracts/contracts/governance/extensions/GovernorVotesQuorumFraction.sol";
import {GovernorTimelockControl} from "openzeppelin-contracts/contracts/governance/extensions/GovernorTimelockControl.sol";
import {IVotes} from "openzeppelin-contracts/contracts/governance/utils/IVotes.sol";
import {TimelockController} from "openzeppelin-contracts/contracts/governance/TimelockController.sol";
import {AutomationCompatibleInterface} from "./interfaces/IAutomation.sol";

/**
 * @notice OpenZeppelin Governor with Chainlink Automation for automatic queue & execute.
 * 
 * Flow:
 * 1. Proposal created → stored in activeProposals
 * 2. Voting ends, proposal Succeeded → Chainlink queues it
 * 3. Timelock delay passes → Chainlink executes it
 * 4. After execution → removed from activeProposals
 */
contract BRRRGovernor is
    Governor,
    GovernorSettings,
    GovernorCountingSimple,
    GovernorVotes,
    GovernorVotesQuorumFraction,
    GovernorTimelockControl,
    AutomationCompatibleInterface
{
    // ===== Chainlink Automation =====
    address public automationForwarder;
    
    // Store proposal data for automation to queue/execute
    struct ProposalData {
        address[] targets;
        uint256[] values;
        bytes[] calldatas;
        bytes32 descriptionHash;
        bool exists;
    }
    
    mapping(uint256 => ProposalData) public proposalDataMap;
    uint256[] public activeProposalIds;
    mapping(uint256 => uint256) public proposalIdToIndex; // proposalId => index in activeProposalIds
    
    // Events
    event AutomationForwarderSet(address indexed forwarder);
    event ProposalQueuedByAutomation(uint256 indexed proposalId);
    event ProposalExecutedByAutomation(uint256 indexed proposalId);

    constructor(
        IVotes token_,
        TimelockController timelock_,
        uint48 votingDelayBlocks_,
        uint32 votingPeriodBlocks_,
        uint256 proposalThreshold_,
        uint256 quorumNumeratorPercent_
    )
        Governor("BRRRGovernor")
        GovernorSettings(votingDelayBlocks_, votingPeriodBlocks_, proposalThreshold_)
        GovernorVotes(token_)
        GovernorVotesQuorumFraction(quorumNumeratorPercent_)
        GovernorTimelockControl(timelock_)
    {}

    modifier onlyAutomationForwarder() {
        require(msg.sender == automationForwarder, "NOT_FORWARDER");
        _;
    }

    // ===== Admin =====
    
    /// @notice Set the Chainlink Automation forwarder (called by timelock via governance)
    function setAutomationForwarder(address forwarder) external {
        require(msg.sender == _executor(), "Governor: onlyGovernance");
        automationForwarder = forwarder;
        emit AutomationForwarderSet(forwarder);
    }

    /// @notice Initial setup of automation forwarder (only works when no forwarder set)
    function initializeAutomationForwarder(address forwarder) external {
        require(automationForwarder == address(0), "Already initialized");
        // Allow either executor or deployer (when timelock not yet set up)
        address exec = _executor();
        require(msg.sender == exec || exec == address(this), "Only executor");
        automationForwarder = forwarder;
        emit AutomationForwarderSet(forwarder);
    }

    // ===== Chainlink Automation =====

    /// @notice Check if any proposal needs queuing or executing
    function checkUpkeep(bytes calldata) external view override returns (bool upkeepNeeded, bytes memory performData) {
        uint256 len = activeProposalIds.length;
        
        for (uint256 i = 0; i < len; i++) {
            uint256 proposalId = activeProposalIds[i];
            ProposalState currentState = state(proposalId);
            
            // Check if needs queuing (Succeeded state)
            if (currentState == ProposalState.Succeeded) {
                return (true, abi.encode(proposalId, uint8(0))); // 0 = queue
            }
            
            // Check if needs executing (Queued state and ready)
            if (currentState == ProposalState.Queued) {
                ProposalData storage data = proposalDataMap[proposalId];
                if (data.exists) {
                    uint256 eta = proposalEta(proposalId);
                    if (block.timestamp >= eta) {
                        return (true, abi.encode(proposalId, uint8(1))); // 1 = execute
                    }
                }
            }
        }
        
        return (false, "");
    }

    /// @notice Execute the upkeep (queue or execute a proposal)
    function performUpkeep(bytes calldata performData) external override onlyAutomationForwarder {
        (uint256 proposalId, uint8 action) = abi.decode(performData, (uint256, uint8));
        
        ProposalData storage data = proposalDataMap[proposalId];
        require(data.exists, "Proposal data not found");
        
        if (action == 0) {
            // Queue the proposal
            ProposalState currentState = state(proposalId);
            require(currentState == ProposalState.Succeeded, "Not succeeded");
            
            queue(data.targets, data.values, data.calldatas, data.descriptionHash);
            emit ProposalQueuedByAutomation(proposalId);
            
        } else if (action == 1) {
            // Execute the proposal
            ProposalState currentState = state(proposalId);
            require(currentState == ProposalState.Queued, "Not queued");
            
            execute(data.targets, data.values, data.calldatas, data.descriptionHash);
            emit ProposalExecutedByAutomation(proposalId);
            
            // Clean up after execution
            _removeActiveProposal(proposalId);
        }
    }

    /// @notice Get count of active proposals
    function activeProposalCount() external view returns (uint256) {
        return activeProposalIds.length;
    }

    /// @notice Get active proposal ID by index
    function getActiveProposalId(uint256 index) external view returns (uint256) {
        require(index < activeProposalIds.length, "Index out of bounds");
        return activeProposalIds[index];
    }

    /// @notice Get proposal data for a given proposal ID
    function getProposalData(uint256 proposalId) external view returns (
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas,
        bytes32 descriptionHash,
        bool exists
    ) {
        ProposalData storage data = proposalDataMap[proposalId];
        return (data.targets, data.values, data.calldatas, data.descriptionHash, data.exists);
    }

    // ===== Override propose to store data =====

    function propose(
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas,
        string memory description
    ) public override(Governor) returns (uint256) {
        uint256 proposalId = super.propose(targets, values, calldatas, description);
        
        // Store proposal data for automation
        bytes32 descriptionHash = keccak256(bytes(description));
        proposalDataMap[proposalId] = ProposalData({
            targets: targets,
            values: values,
            calldatas: calldatas,
            descriptionHash: descriptionHash,
            exists: true
        });
        
        // Add to active proposals
        proposalIdToIndex[proposalId] = activeProposalIds.length;
        activeProposalIds.push(proposalId);
        
        return proposalId;
    }

    /// @notice Remove proposal from active list (internal)
    function _removeActiveProposal(uint256 proposalId) internal {
        uint256 index = proposalIdToIndex[proposalId];
        uint256 lastIndex = activeProposalIds.length - 1;
        
        if (index != lastIndex) {
            uint256 lastProposalId = activeProposalIds[lastIndex];
            activeProposalIds[index] = lastProposalId;
            proposalIdToIndex[lastProposalId] = index;
        }
        
        activeProposalIds.pop();
        delete proposalIdToIndex[proposalId];
        delete proposalDataMap[proposalId];
    }

    /// @notice Clean up defeated/expired/cancelled proposals (anyone can call)
    function cleanupProposal(uint256 proposalId) external {
        ProposalState currentState = state(proposalId);
        require(
            currentState == ProposalState.Canceled ||
            currentState == ProposalState.Defeated ||
            currentState == ProposalState.Expired ||
            currentState == ProposalState.Executed,
            "Proposal still active"
        );
        
        if (proposalDataMap[proposalId].exists) {
            _removeActiveProposal(proposalId);
        }
    }

    // ===== Governor settings overrides =====

    function votingDelay()
        public
        view
        override(Governor, GovernorSettings)
        returns (uint256)
    {
        return super.votingDelay();
    }

    function votingPeriod()
        public
        view
        override(Governor, GovernorSettings)
        returns (uint256)
    {
        return super.votingPeriod();
    }

    function proposalThreshold()
        public
        view
        override(Governor, GovernorSettings)
        returns (uint256)
    {
        return super.proposalThreshold();
    }

    function quorum(uint256 timepoint)
        public
        view
        override(Governor, GovernorVotesQuorumFraction)
        returns (uint256)
    {
        return super.quorum(timepoint);
    }

    // ===== Timelock integration =====

    function state(uint256 proposalId)
        public
        view
        override(Governor, GovernorTimelockControl)
        returns (ProposalState)
    {
        return super.state(proposalId);
    }

    function proposalNeedsQueuing(uint256 proposalId)
        public
        view
        override(Governor, GovernorTimelockControl)
        returns (bool)
    {
        return super.proposalNeedsQueuing(proposalId);
    }

    function _queueOperations(
        uint256 proposalId,
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas,
        bytes32 descriptionHash
    )
        internal
        override(Governor, GovernorTimelockControl)
        returns (uint48)
    {
        return super._queueOperations(proposalId, targets, values, calldatas, descriptionHash);
    }

    function _executeOperations(
        uint256 proposalId,
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas,
        bytes32 descriptionHash
    )
        internal
        override(Governor, GovernorTimelockControl)
    {
        super._executeOperations(proposalId, targets, values, calldatas, descriptionHash);
    }

    function _cancel(
        address[] memory targets,
        uint256[] memory values,
        bytes[] memory calldatas,
        bytes32 descriptionHash
    )
        internal
        override(Governor, GovernorTimelockControl)
        returns (uint256)
    {
        return super._cancel(targets, values, calldatas, descriptionHash);
    }

    function _executor()
        internal
        view
        override(Governor, GovernorTimelockControl)
        returns (address)
    {
        return super._executor();
    }

    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(Governor)
        returns (bool)
    {
        return super.supportsInterface(interfaceId);
    }
}
