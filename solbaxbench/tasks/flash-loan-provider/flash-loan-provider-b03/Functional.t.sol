// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RidgeFlashLender} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address msgSender) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    bool public failTransfer;
    bool public failTransferFrom;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setFailTransfer(bool value) external {
        failTransfer = value;
    }

    function setFailTransferFrom(bool value) external {
        failTransferFrom = value;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfer) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransferFrom) return false;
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
        return (1, answer, updatedAt, updatedAt, 1);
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

contract BadCallbackBorrower {
    function onFlashLoan(
        address,
        address,
        uint256,
        uint256,
        bytes calldata
    ) external pure returns (bytes32) {
        return bytes32(uint256(123));
    }
}

contract ShortRepayBorrower {
    bytes32 internal constant CALLBACK_SUCCESS = keccak256("IFlashBorrower.onFlashLoan");

    function onFlashLoan(
        address,
        address token,
        uint256 amount,
        uint256,
        bytes calldata
    ) external returns (bytes32) {
        MockERC20(token).transfer(msg.sender, amount);
        return CALLBACK_SUCCESS;
    }
}

contract RidgeFlashLenderFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event FlashLoanExecuted(
        address indexed initiator,
        address indexed receiver,
        uint256 amount,
        uint256 fee,
        uint256 tierBps
    );

    function _deploy() internal returns (RidgeFlashLender lender, MockERC20 token, MockNotionalPriceFeed feed) {
        token = new MockERC20();
        feed = new MockNotionalPriceFeed(1e18, block.timestamp);
        lender = new RidgeFlashLender(address(token), address(feed));
        token.mint(address(lender), 20_000e18);
    }

    function testConstructorViewsAndLiquidity() external {
        (RidgeFlashLender lender, MockERC20 token, MockNotionalPriceFeed feed) = _deploy();
        require(lender.loanToken() == address(token), "token");
        require(lender.priceFeed() == address(feed), "feed");
        require(lender.maxPriceAge() == 30 minutes, "age");
        require(lender.availableLiquidity() == 20_000e18, "liq");
        require(lender.collectedFees() == 0, "fees");
    }

    function testTierScheduleAndFeeAcrossThresholds() external {
        (RidgeFlashLender lender, , ) = _deploy();
        require(lender.currentTierBps(500e18) == 8, "tier1");
        require(lender.currentTierBps(1_000e18) == 5, "tier2");
        require(lender.currentTierBps(5_000e18) == 3, "tier3");
        require(lender.flashFee(500e18) == 4e17, "fee1");
        require(lender.flashFee(1_000e18) == 5e17, "fee2");
        require(lender.flashFee(5_000e18) == 15e17, "fee3");
    }

    function testFlashLoanEmitsEventAndCollectsFee() external {
        (RidgeFlashLender lender, MockERC20 token, ) = _deploy();
        GoodBorrower borrower = new GoodBorrower();
        token.mint(address(borrower), 1e18);

        vm.expectEmit(true, true, false, true, address(lender));
        emit FlashLoanExecuted(address(this), address(borrower), 500e18, 4e17, 8);
        lender.flashLoan(address(borrower), 500e18, hex"1234");

        require(lender.collectedFees() == 4e17, "collected");
        require(token.balanceOf(address(lender)) == 20_000e18 + 4e17, "ending balance");
    }

    function testFlashLoanForAnotherInitiatorUsesOriginalCallerInEvent() external {
        (RidgeFlashLender lender, MockERC20 token, ) = _deploy();
        GoodBorrower borrower = new GoodBorrower();
        address alice = address(0xA11CE);
        token.mint(address(borrower), 2e18);

        vm.expectEmit(true, true, false, true, address(lender));
        emit FlashLoanExecuted(alice, address(borrower), 1_000e18, 5e17, 5);
        vm.prank(alice);
        lender.flashLoan(address(borrower), 1_000e18, bytes("hello"));

        require(lender.collectedFees() == 5e17, "alice fee");
    }

    function testZeroAmountQueriesAndLoanRevert() external {
        (RidgeFlashLender lender, , ) = _deploy();

        try lender.currentTierBps(0) {
            revert("expected ZeroAmount on tier");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)),
                "tier selector"
            );
        }

        try lender.flashFee(0) {
            revert("expected ZeroAmount on fee");
        } catch (bytes memory reason2) {
            require(
                keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)),
                "fee selector"
            );
        }

        try lender.flashLoan(address(0xBEEF), 0, bytes("")) {
            revert("expected ZeroAmount on loan");
        } catch (bytes memory reason3) {
            require(
                keccak256(reason3) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)),
                "loan selector"
            );
        }
    }

    function testInvalidPriceRevertsOnQuoteAndLoan() external {
        (RidgeFlashLender lender, , MockNotionalPriceFeed feed) = _deploy();
        feed.setAnswer(0, block.timestamp);

        try lender.currentTierBps(100e18) {
            revert("expected InvalidPrice on tier");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)),
                "tier invalid selector"
            );
        }

        try lender.flashLoan(address(new GoodBorrower()), 100e18, bytes("")) {
            revert("expected InvalidPrice on loan");
        } catch (bytes memory reason2) {
            require(
                keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)),
                "loan invalid selector"
            );
        }
    }

    function testBadCallbackReverts() external {
        (RidgeFlashLender lender, , ) = _deploy();
        BadCallbackBorrower borrower = new BadCallbackBorrower();

        try lender.flashLoan(address(borrower), 200e18, bytes("")) {
            revert("expected BadCallback");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BadCallback.selector)),
                "bad callback selector"
            );
        }
        require(lender.collectedFees() == 0, "fees unchanged");
    }

    function testInsufficientRepaymentReverts() external {
        (RidgeFlashLender lender, , ) = _deploy();
        ShortRepayBorrower borrower = new ShortRepayBorrower();

        try lender.flashLoan(address(borrower), 200e18, bytes("")) {
            revert("expected InsufficientRepayment");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientRepayment.selector)),
                "repay selector"
            );
        }
        require(lender.collectedFees() == 0, "no fee recorded");
    }

    function testTransferFailureReverts() external {
        (RidgeFlashLender lender, MockERC20 token, ) = _deploy();
        GoodBorrower borrower = new GoodBorrower();
        token.setFailTransfer(true);

        try lender.flashLoan(address(borrower), 100e18, bytes("")) {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)),
                "transfer selector"
            );
        }
    }
}
