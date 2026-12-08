// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract WrenMerkleConversionDrop is IContract {
    address private immutable owner;
    address private immutable inputAsset;
    address private immutable outputAsset;
    bytes32 private immutable commitment;
    address private priceFeed;
    mapping(address => bool) private used;

    constructor(address input_, address output_, address feed_, bytes32 root_) {
        if (input_ == address(0) || output_ == address(0) || feed_ == address(0)) revert ZeroAddress();
        owner = msg.sender;
        inputAsset = input_;
        outputAsset = output_;
        priceFeed = feed_;
        commitment = root_;
    }

    function admin() external view override returns (address) { return owner; }
    function inputToken() external view override returns (address) { return inputAsset; }
    function outputToken() external view override returns (address) { return outputAsset; }
    function feed() external view override returns (address) { return priceFeed; }
    function root() external view override returns (bytes32) { return commitment; }
    function claimed(address account) external view override returns (bool) { return used[account]; }

    function setFeed(address newFeed) external override {
        if (msg.sender != owner) revert NotAdmin();
        if (newFeed == address(0)) revert ZeroAddress();
        priceFeed = newFeed;
        emit FeedChanged(newFeed);
    }

    function claim(uint256 inputAmount, bytes32[] calldata proof) external override {
        if (used[msg.sender]) revert AlreadyClaimed();
        if (inputAmount == 0) revert ZeroAmount();
        bytes32 h = keccak256(abi.encode(msg.sender, inputAmount));
        for (uint256 i = 0; i < proof.length; i++) {
            bytes32 sibling = proof[i];
            h = h < sibling ? keccak256(abi.encodePacked(h, sibling)) : keccak256(abi.encodePacked(sibling, h));
        }
        if (h != commitment) revert InvalidProof();
        uint256 outputAmount = inputAmount * IPriceFeed(priceFeed).quote() / 1e18;
        if (outputAmount == 0) revert ZeroAmount();
        used[msg.sender] = true;
        if (!IERC20(inputAsset).transferFrom(msg.sender, address(this), inputAmount)) revert TransferFailed();
        if (!IERC20(outputAsset).transfer(msg.sender, outputAmount)) revert TransferFailed();
        emit Converted(msg.sender, inputAmount, outputAmount);
    }
}
