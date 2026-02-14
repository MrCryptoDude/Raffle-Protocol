// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";
import {ERC20Permit} from "openzeppelin-contracts/contracts/token/ERC20/extensions/ERC20Permit.sol";
import {ERC20Votes} from "openzeppelin-contracts/contracts/token/ERC20/extensions/ERC20Votes.sol";
import {Nonces} from "openzeppelin-contracts/contracts/utils/Nonces.sol";

contract BRRR is ERC20, ERC20Permit, ERC20Votes {
    error ZeroAddress();

    uint256 public constant TOTAL_SUPPLY = 69_000_000e18;

    constructor(string memory name_, string memory symbol_, address initialHolder_)
        ERC20(name_, symbol_)
        ERC20Permit(name_)
    {
        if (initialHolder_ == address(0)) revert ZeroAddress();
        _mint(initialHolder_, TOTAL_SUPPLY);
    }

    function _update(address from, address to, uint256 value)
        internal
        override(ERC20, ERC20Votes)
    {
        super._update(from, to, value);
    }

    function nonces(address owner)
        public
        view
        override(ERC20Permit, Nonces)
        returns (uint256)
    {
        return super.nonces(owner);
    }
}
