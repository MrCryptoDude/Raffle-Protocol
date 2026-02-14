// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface INonfungiblePositionManager {
    struct MintParams {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }

    struct IncreaseLiquidityParams {
        uint256 tokenId;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        uint256 deadline;
    }

    struct DecreaseLiquidityParams {
        uint256 tokenId;
        uint128 liquidity;
        uint256 amount0Min;
        uint256 amount1Min;
        uint256 deadline;
    }

    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }

    function mint(MintParams calldata params)
        external
        returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);

    function increaseLiquidity(IncreaseLiquidityParams calldata params)
        external
        returns (uint128 liquidity, uint256 amount0, uint256 amount1);

    function decreaseLiquidity(DecreaseLiquidityParams calldata params)
        external
        returns (uint256 amount0, uint256 amount1);

    function collect(CollectParams calldata params)
        external
        returns (uint256 amount0, uint256 amount1);
}

/**
 * @notice Protocol-Owned Liquidity treasury (Uniswap v3 position) with full governance control.
 * - Owned by Timelock (DAO)
 * - Governance can: collect, compound, decrease liquidity, transfer NFT, withdraw ERC20
 * - Anyone can call compound() to keep it “automatic” (permissionless trigger).
 */
contract LiquidityTreasuryV3V2 is Ownable, IERC721Receiver {
    error TokenIdAlreadySet();
    error TokenIdNotSet();
    error ZeroAddress();
    error NotPositionManager();

    event TokenIdSet(uint256 tokenId);
    event FeesCollected(uint256 amount0, uint256 amount1);
    event LiquidityIncreased(uint128 liquidity, uint256 used0, uint256 used1);
    event LiquidityDecreased(uint256 amount0, uint256 amount1);
    event ERC20Withdrawn(address indexed token, address indexed to, uint256 amount);
    event PositionTransferred(address indexed to, uint256 tokenId);

    address public immutable token0;
    address public immutable token1;
    address public immutable positionManager;

    uint256 public tokenId; // 0 = not minted/received yet

    constructor(
        address _positionManager,
        address _token0,
        address _token1,
        address timelockOwner
    ) Ownable(timelockOwner) {
        if (_positionManager == address(0) || _token0 == address(0) || _token1 == address(0) || timelockOwner == address(0)) {
            revert ZeroAddress();
        }
        positionManager = _positionManager;
        token0 = _token0;
        token1 = _token1;

        // Allow manager to move tokens for mint/increase.
        IERC20(_token0).approve(_positionManager, type(uint256).max);
        IERC20(_token1).approve(_positionManager, type(uint256).max);
    }

    // Accept the position NFT only from the configured manager, only once.
    function onERC721Received(address, address, uint256 _tokenId, bytes calldata)
        external
        override
        returns (bytes4)
    {
        if (msg.sender != positionManager) revert NotPositionManager();
        if (tokenId != 0) revert TokenIdAlreadySet();
        tokenId = _tokenId;
        emit TokenIdSet(_tokenId);
        return IERC721Receiver.onERC721Received.selector;
    }

    /// @notice Mint the POL position using tokens already held by this contract. DAO-only.
    function mintPosition(
        uint24 fee,
        int24 tickLower,
        int24 tickUpper,
        uint256 amount0Desired,
        uint256 amount1Desired,
        uint256 amount0Min,
        uint256 amount1Min,
        uint256 deadline
    ) external onlyOwner returns (uint256 _tokenId) {
        if (tokenId != 0) revert TokenIdAlreadySet();

        (uint256 id,,,) =
            INonfungiblePositionManager(positionManager).mint(
                INonfungiblePositionManager.MintParams({
                    token0: token0,
                    token1: token1,
                    fee: fee,
                    tickLower: tickLower,
                    tickUpper: tickUpper,
                    amount0Desired: amount0Desired,
                    amount1Desired: amount1Desired,
                    amount0Min: amount0Min,
                    amount1Min: amount1Min,
                    recipient: address(this),
                    deadline: deadline
                })
            );

        // tokenId is usually set via onERC721Received during mint; ensure it is set.
        if (tokenId == 0) {
            tokenId = id;
            emit TokenIdSet(id);
        }
        return tokenId;
    }

    /// @notice Collect fees to this contract. DAO-only.
    function collectFees(uint128 amount0Max, uint128 amount1Max)
        public
        onlyOwner
        returns (uint256 collected0, uint256 collected1)
    {
        if (tokenId == 0) revert TokenIdNotSet();
        (collected0, collected1) =
            INonfungiblePositionManager(positionManager).collect(
                INonfungiblePositionManager.CollectParams({
                    tokenId: tokenId,
                    recipient: address(this),
                    amount0Max: amount0Max,
                    amount1Max: amount1Max
                })
            );
        emit FeesCollected(collected0, collected1);
    }

    /// @notice Increase liquidity using balances held by this contract. DAO-only.
    function increaseLiquidity(
        uint256 amount0Desired,
        uint256 amount1Desired,
        uint256 amount0Min,
        uint256 amount1Min,
        uint256 deadline
    ) public onlyOwner returns (uint128 liquidity, uint256 used0, uint256 used1) {
        if (tokenId == 0) revert TokenIdNotSet();
        (liquidity, used0, used1) =
            INonfungiblePositionManager(positionManager).increaseLiquidity(
                INonfungiblePositionManager.IncreaseLiquidityParams({
                    tokenId: tokenId,
                    amount0Desired: amount0Desired,
                    amount1Desired: amount1Desired,
                    amount0Min: amount0Min,
                    amount1Min: amount1Min,
                    deadline: deadline
                })
            );
        emit LiquidityIncreased(liquidity, used0, used1);
    }

    /// @notice Permissionless “automatic” compounding trigger:
    /// anyone can call to collect all fees into this contract.
    /// (DAO decides later if/when to reinvest, or you can add a DAO-only reinvest plan.)
    function compound() external {
        if (tokenId == 0) revert TokenIdNotSet();
        // collect max; this is safe to be permissionless because fees go to this contract
        INonfungiblePositionManager(positionManager).collect(
            INonfungiblePositionManager.CollectParams({
                tokenId: tokenId,
                recipient: address(this),
                amount0Max: type(uint128).max,
                amount1Max: type(uint128).max
            })
        );
    }

    /// @notice Decrease liquidity (e.g., for migration). DAO-only.
    function decreaseLiquidity(
        uint128 liquidity,
        uint256 amount0Min,
        uint256 amount1Min,
        uint256 deadline
    ) external onlyOwner returns (uint256 amount0, uint256 amount1) {
        if (tokenId == 0) revert TokenIdNotSet();
        (amount0, amount1) =
            INonfungiblePositionManager(positionManager).decreaseLiquidity(
                INonfungiblePositionManager.DecreaseLiquidityParams({
                    tokenId: tokenId,
                    liquidity: liquidity,
                    amount0Min: amount0Min,
                    amount1Min: amount1Min,
                    deadline: deadline
                })
            );
        emit LiquidityDecreased(amount0, amount1);
    }

    /// @notice Withdraw any ERC20 held by this contract. DAO-only (migration/emergency).
    function withdrawERC20(address token, address to, uint256 amount) external onlyOwner {
        if (token == address(0) || to == address(0)) revert ZeroAddress();
        IERC20(token).transfer(to, amount);
        emit ERC20Withdrawn(token, to, amount);
    }

    /// @notice Transfer the Uniswap v3 position NFT out (migration to new treasury/exchange). DAO-only.
    function transferPositionNFT(address to) external onlyOwner {
        if (tokenId == 0) revert TokenIdNotSet();
        if (to == address(0)) revert ZeroAddress();
        IERC721(positionManager).safeTransferFrom(address(this), to, tokenId);
        emit PositionTransferred(to, tokenId);
        // NOTE: tokenId is not cleared; this contract simply no longer owns it.
    }
}
