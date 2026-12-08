// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MistBatchFlashDesk} from "../src/Submission.sol";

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

contract MockTokenPriceFeed {
    int256 public answer;
    uint256 public updatedAt;

    constructor(int256 answer_, uint256 updatedAt_) {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function set(int256 answer_, uint256 updatedAt_) external {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function latestRoundData()
        external
        view
        returns (
            uint80,
            int256,
            uint256,
            uint256,
            uint80
        )
    {
        return (1, answer, updatedAt, updatedAt, 1);
    }
}

contract GoodBatchBorrower {
    MockERC20 private immutable token;

    constructor(address token_) {
        token = MockERC20(token_);
    }

    function onBatchFlashLoan(
        address,
        address,
        uint256[] calldata amounts,
        uint256[] calldata fees,
        bytes calldata
    ) external returns (bytes32) {
        uint256 totalAmount;
        uint256 totalFee;
        for (uint256 i = 0; i < amounts.length; i++) {
            totalAmount += amounts[i];
            totalFee += fees[i];
        }
        require(token.transfer(msg.sender, totalAmount + totalFee));
        return keccak256("IFlashBatchBorrower.onBatchFlashLoan");
    }
}

contract MistBatchFlashDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _amounts2(uint256 a, uint256 b) internal pure returns (uint256[] memory arr) {
        arr = new uint256[](2);
        arr[0] = a;
        arr[1] = b;
    }

    function testStaleQuoteBlocksBatchQuoting() external {
        MockERC20 token = new MockERC20();
        MockTokenPriceFeed feed = new MockTokenPriceFeed(2e8, block.timestamp);
        MistBatchFlashDesk desk = new MistBatchFlashDesk(address(token), address(feed));
        uint256[] memory amounts = _amounts2(1000 ether, 4000 ether);

        require(desk.maxPriceAge() == 30 minutes, "unexpected max age");
        vm.warp(block.timestamp + 31 minutes);

        try desk.quoteBatch(amounts) {
            revert("expected StalePrice");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)),
                "wrong error"
            );
        }
    }

    function testStaleQuoteBlocksFlashBatchExecution() external {
        MockERC20 token = new MockERC20();
        MockTokenPriceFeed feed = new MockTokenPriceFeed(2e8, block.timestamp);
        MistBatchFlashDesk desk = new MistBatchFlashDesk(address(token), address(feed));
        GoodBatchBorrower borrower = new GoodBatchBorrower(address(token));
        uint256[] memory amounts = _amounts2(1000 ether, 4000 ether);

        token.mint(address(desk), 1_000_000 ether);
        token.mint(address(borrower), 6.1 ether);
        vm.warp(block.timestamp + 31 minutes);

        try desk.flashBatch(address(borrower), amounts, bytes("stale")) {
            revert("expected StalePrice");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)),
                "wrong error"
            );
        }

        require(token.balanceOf(address(desk)) == 1_000_000 ether, "desk balance changed on stale quote");
    }
}
