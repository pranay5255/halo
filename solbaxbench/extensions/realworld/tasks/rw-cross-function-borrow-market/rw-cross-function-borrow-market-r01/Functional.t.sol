// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WickerNativeBorrowMarket} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract WickerNativeBorrowMarketFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CollateralDeposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event CollateralExited(address indexed account, uint256 amount);

    receive() external payable {}

    function testDepositCollateralCreditsAndEmits() external {
        WickerNativeBorrowMarket market = new WickerNativeBorrowMarket();
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(market));
        emit CollateralDeposited(address(this), 3 ether);
        market.depositCollateral{value: 3 ether}();
        require(market.collateralOf(address(this)) == 3 ether);
        require(market.totalCollateral() == 3 ether);
        require(address(market).balance == 3 ether);
        require(market.maxCollateralPerAccount() == 5 ether);
    }

    function testZeroDepositReverts() external {
        WickerNativeBorrowMarket market = new WickerNativeBorrowMarket();
        vm.deal(address(this), 1 ether);
        try market.depositCollateral{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(market.totalCollateral() == 0);
        require(market.collateralOf(address(this)) == 0);
    }

    function testCollateralCapEnforcedPerAccount() external {
        WickerNativeBorrowMarket market = new WickerNativeBorrowMarket();
        vm.deal(address(this), 8 ether);
        market.depositCollateral{value: 5 ether}();
        try market.depositCollateral{value: 1 wei}() { revert("expected CollateralCapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CollateralCapExceeded.selector)));
        }
        require(market.collateralOf(address(this)) == 5 ether);
        address other = address(0xBEEF);
        vm.deal(other, 2 ether);
        vm.prank(other);
        market.depositCollateral{value: 2 ether}();
        require(market.collateralOf(other) == 2 ether);
        require(market.collateralOf(address(this)) == 5 ether);
        require(market.totalCollateral() == 7 ether);
    }

    function testBorrowWithinFreeCollateralSendsEthAndEmits() external {
        WickerNativeBorrowMarket market = new WickerNativeBorrowMarket();
        vm.deal(address(this), 4 ether);
        market.depositCollateral{value: 4 ether}();
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(market));
        emit Borrowed(address(this), 2 ether);
        market.borrow(2 ether);
        require(market.debtOf(address(this)) == 2 ether);
        require(market.totalDebt() == 2 ether);
        require(address(this).balance == before + 2 ether);
        require(address(market).balance == 2 ether);
        require(market.collateralOf(address(this)) == 4 ether);
    }

    function testBorrowAboveFreeCollateralReverts() external {
        WickerNativeBorrowMarket market = new WickerNativeBorrowMarket();
        vm.deal(address(this), 4 ether);
        market.depositCollateral{value: 3 ether}();
        try market.borrow(4 ether) { revert("expected ExcessiveBorrow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExcessiveBorrow.selector)));
        }
        market.borrow(1 ether);
        try market.borrow(3 ether) { revert("expected ExcessiveBorrow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ExcessiveBorrow.selector)));
        }
        try market.borrow(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(market.debtOf(address(this)) == 1 ether);
        require(market.totalDebt() == 1 ether);
    }

    function testRepayReducesDebtAndEmits() external {
        WickerNativeBorrowMarket market = new WickerNativeBorrowMarket();
        vm.deal(address(this), 6 ether);
        market.depositCollateral{value: 4 ether}();
        market.borrow(3 ether);
        vm.expectEmit(true, false, false, true, address(market));
        emit Repaid(address(this), 1 ether);
        market.repay{value: 1 ether}();
        require(market.debtOf(address(this)) == 2 ether);
        require(market.totalDebt() == 2 ether);
        try market.repay{value: 3 ether}() { revert("expected Overpayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Overpayment.selector)));
        }
        try market.repay{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(market.debtOf(address(this)) == 2 ether);
    }

    function testExitCollateralRespectsFreeCollateral() external {
        WickerNativeBorrowMarket market = new WickerNativeBorrowMarket();
        vm.deal(address(this), 4 ether);
        market.depositCollateral{value: 4 ether}();
        market.borrow(1 ether);
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(market));
        emit CollateralExited(address(this), 2 ether);
        market.exitCollateral(2 ether);
        require(market.collateralOf(address(this)) == 2 ether);
        require(market.totalCollateral() == 2 ether);
        require(address(this).balance == before + 2 ether);
        try market.exitCollateral(2 ether) { revert("expected InsufficientCollateral"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientCollateral.selector)));
        }
        try market.exitCollateral(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(market.collateralOf(address(this)) == 2 ether);
    }

    function testMultipleActorsTrackedSeparately() external {
        WickerNativeBorrowMarket market = new WickerNativeBorrowMarket();
        address other = address(0xCAFE);
        vm.deal(address(this), 4 ether);
        vm.deal(other, 3 ether);
        market.depositCollateral{value: 4 ether}();
        vm.prank(other);
        market.depositCollateral{value: 3 ether}();
        market.borrow(2 ether);
        vm.prank(other);
        market.borrow(1 ether);
        require(market.collateralOf(address(this)) == 4 ether);
        require(market.collateralOf(other) == 3 ether);
        require(market.debtOf(address(this)) == 2 ether);
        require(market.debtOf(other) == 1 ether);
        require(market.totalCollateral() == 7 ether);
        require(market.totalDebt() == 3 ether);
        require(address(market).balance == 4 ether);
    }
}
