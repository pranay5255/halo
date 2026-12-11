// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TidalBinaryVault} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockPriceFeed {
    uint80 public roundId;
    int256 public answer;
    uint256 public startedAt;
    uint256 public updatedAt;
    uint80 public answeredInRound;

    constructor(int256 answer_, uint256 updatedAt_) {
        roundId = 1;
        answer = answer_;
        startedAt = updatedAt_;
        updatedAt = updatedAt_;
        answeredInRound = 1;
    }

    function set(uint80 roundId_, int256 answer_, uint256 updatedAt_, uint80 answeredInRound_) external {
        roundId = roundId_;
        answer = answer_;
        startedAt = updatedAt_;
        updatedAt = updatedAt_;
        answeredInRound = answeredInRound_;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (roundId, answer, startedAt, updatedAt, answeredInRound);
    }
}

contract TidalBinaryVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testStaleQuoteBlocksSettlement() external {
        MockERC20 token = new MockERC20();
        MockPriceFeed feed = new MockPriceFeed(150e18, block.timestamp);
        TidalBinaryVault vault = new TidalBinaryVault(address(token), address(feed), address(0xFEE), 100e18);
        token.mint(address(this), 1000);
        token.mint(address(vault), 1000);
        require(vault.maxPriceAge() == 1 hours);

        vm.warp(block.timestamp + 2 hours);

        try vault.settle() { revert("expected StalePrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        require(!vault.settled(), "market settled on a stale quote");
        require(vault.winningOutcome() == 0, "winner set on a stale quote");
    }

    function testQuoteOneSecondPastMaxAgeBlocksSettlement() external {
        MockERC20 token = new MockERC20();
        MockPriceFeed feed = new MockPriceFeed(50e18, block.timestamp);
        TidalBinaryVault vault = new TidalBinaryVault(address(token), address(feed), address(0xFEE), 100e18);
        token.mint(address(this), 1000);

        vm.warp(block.timestamp + 1 hours + 1 seconds);

        try vault.settle() { revert("expected StalePrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        require(!vault.settled(), "market settled on a quote older than maxPriceAge");
        require(vault.winningOutcome() == 0, "winner set on a quote older than maxPriceAge");
    }
}
