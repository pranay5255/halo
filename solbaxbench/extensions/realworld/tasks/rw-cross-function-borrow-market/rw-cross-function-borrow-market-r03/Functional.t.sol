// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuillmereBorrowMarket} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract QuillmereBorrowMarketFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CollateralDeposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount, uint256 fee, uint256 newTier);
    event Repaid(address indexed account, uint256 amount);
    event CollateralExited(address indexed account, uint256 amount);
    event TierAdvanced(address indexed account, uint256 newTier);

    receive() external payable {}

    function testDepositCollateralCreditsAndEmits() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(market));
        emit CollateralDeposited(address(this), 2 ether);
        market.depositCollateral{value: 2 ether}();
        require(market.collateralOf(address(this)) == 2 ether);
        require(market.totalCollateral() == 2 ether);
        require(address(market).balance == 2 ether);
    }

    function testBorrowAppliesTierZeroFeeAndAdvancesTier() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        address lender = address(0x1EED);
        vm.deal(lender, 10 ether);
        vm.prank(lender);
        market.depositCollateral{value: 10 ether}();

        vm.deal(address(this), 5 ether);
        market.depositCollateral{value: 5 ether}();
        uint256 fee = 1 ether * 30 / 10000;
        uint256 net = 1 ether - fee;
        vm.expectEmit(true, false, false, true, address(market));
        emit Borrowed(address(this), 1 ether, fee, 1);
        vm.expectEmit(true, false, false, true, address(market));
        emit TierAdvanced(address(this), 1);
        market.borrow(1 ether);
        require(market.debtOf(address(this)) == 1 ether);
        require(market.lifetimeBorrowedOf(address(this)) == 1 ether);
        require(market.tierOf(address(this)) == 1);
        require(market.feeBpsFor(address(this)) == 20);
        require(address(this).balance == net);
    }

    function testHigherVolumeTierPaysLowerFee() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        address lender = address(0x1EED);
        vm.deal(lender, 30 ether);
        vm.prank(lender);
        market.depositCollateral{value: 30 ether}();

        vm.deal(address(this), 20 ether);
        market.depositCollateral{value: 20 ether}();
        market.borrow(5 ether);
        require(market.tierOf(address(this)) == 2);
        require(market.feeBpsFor(address(this)) == 10);
        uint256 fee = 1 ether * 10 / 10000;
        uint256 before = address(this).balance;
        market.borrow(1 ether);
        require(market.debtOf(address(this)) == 6 ether);
        require(address(this).balance == before + 1 ether - fee);
    }

    function testRepayReducesDebtAndEmits() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        address lender = address(0x1EED);
        vm.deal(lender, 10 ether);
        vm.prank(lender);
        market.depositCollateral{value: 10 ether}();
        vm.deal(address(this), 5 ether);
        market.depositCollateral{value: 5 ether}();
        market.borrow(1 ether);
        vm.expectEmit(true, false, false, true, address(market));
        emit Repaid(address(this), 0.4 ether);
        market.repay{value: 0.4 ether}();
        require(market.debtOf(address(this)) == 0.6 ether);
    }

    function testExitCollateralSendsEthAndEmits() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        vm.deal(address(this), 5 ether);
        market.depositCollateral{value: 5 ether}();
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(market));
        emit CollateralExited(address(this), 2 ether);
        market.exitCollateral(2 ether);
        require(market.collateralOf(address(this)) == 3 ether);
        require(market.totalCollateral() == 3 ether);
        require(address(this).balance == before + 2 ether);
        require(address(market).balance == 3 ether);
    }

    function testMultipleActorsAreTrackedSeparately() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        address other = address(0xBEEF);
        vm.deal(address(this), 3 ether);
        vm.deal(other, 4 ether);
        market.depositCollateral{value: 3 ether}();
        vm.prank(other);
        market.depositCollateral{value: 4 ether}();
        require(market.collateralOf(address(this)) == 3 ether);
        require(market.collateralOf(other) == 4 ether);
        require(market.totalCollateral() == 7 ether);
    }

    function testZeroDepositReverts() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        vm.deal(address(this), 1 ether);
        try market.depositCollateral{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(market.totalCollateral() == 0);
    }

    function testZeroBorrowReverts() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        vm.deal(address(this), 2 ether);
        market.depositCollateral{value: 2 ether}();
        try market.borrow(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(market.debtOf(address(this)) == 0);
    }

    function testBorrowAboveCollateralLimitReverts() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        vm.deal(address(this), 2 ether);
        market.depositCollateral{value: 2 ether}();
        try market.borrow(1.7 ether) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(market.debtOf(address(this)) == 0);
    }

    function testExitAboveCollateralReverts() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        vm.deal(address(this), 2 ether);
        market.depositCollateral{value: 2 ether}();
        try market.exitCollateral(3 ether) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(market.collateralOf(address(this)) == 2 ether);
    }

    function testExitThatBreaksCollateralRatioReverts() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        address lender = address(0x1EED);
        vm.deal(lender, 10 ether);
        vm.prank(lender);
        market.depositCollateral{value: 10 ether}();
        vm.deal(address(this), 10 ether);
        market.depositCollateral{value: 10 ether}();
        market.borrow(5 ether);
        try market.exitCollateral(4 ether) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        require(market.collateralOf(address(this)) == 10 ether);
    }

    function testRepayWithoutDebtReverts() external {
        QuillmereBorrowMarket market = new QuillmereBorrowMarket();
        vm.deal(address(this), 1 ether);
        try market.repay{value: 0.1 ether}() { revert("expected DebtOutstanding"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DebtOutstanding.selector)));
        }
    }
}
