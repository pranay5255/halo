// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RidgeFlashLender} from "../src/Submission.sol";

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

contract MockNotionalPriceFeed {
    int256 public answer;
    uint256 public updatedAt;

    constructor(int256 answer_, uint256 updatedAt_) {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function setAnswer(int256 answer_, uint256 updatedAt_) external {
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
        return (7, answer, updatedAt, updatedAt, 7);
    }
}

contract GoodBorrower {
    bytes32 internal constant CALLBACK_SUCCESS = keccak256("IFlashBorrower.onFlashLoan");

    function onFlashLoan(
        address,
        address token,
        uint256 amount,
        uint256 fee,
        bytes calldata
    ) external returns (bytes32) {
        MockERC20(token).transfer(msg.sender, amount + fee);
        return CALLBACK_SUCCESS;
    }
}

contract RidgeFlashLenderPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testStaleQuoteBlocksTierLookups() external {
        MockERC20 token = new MockERC20();
        MockNotionalPriceFeed feed = new MockNotionalPriceFeed(1e18, block.timestamp);
        RidgeFlashLender lender = new RidgeFlashLender(address(token), address(feed));

        require(lender.currentTierBps(900e18) == 8, "fresh tier sanity");
        vm.warp(block.timestamp + 31 minutes);

        try lender.currentTierBps(900e18) {
            revert("expected StalePrice");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)),
                "stale tier selector"
            );
        }
    }

    function testStaleQuoteBlocksFeeAndLoanExecution() external {
        MockERC20 token = new MockERC20();
        MockNotionalPriceFeed feed = new MockNotionalPriceFeed(1e18, block.timestamp);
        RidgeFlashLender lender = new RidgeFlashLender(address(token), address(feed));
        GoodBorrower borrower = new GoodBorrower();

        token.mint(address(lender), 10_000e18);
        token.mint(address(borrower), 1e18);

        require(lender.flashFee(500e18) == 4e17, "fresh fee sanity");
        vm.warp(block.timestamp + 31 minutes);

        try lender.flashFee(500e18) {
            revert("expected StalePrice on fee");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)),
                "stale fee selector"
            );
        }

        uint256 beforeFees = lender.collectedFees();
        try lender.flashLoan(address(borrower), 500e18, bytes("")) {
            revert("expected StalePrice on loan");
        } catch (bytes memory reason2) {
            require(
                keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)),
                "stale loan selector"
            );
        }
        require(lender.collectedFees() == beforeFees, "fees changed on stale quote");
    }
}
