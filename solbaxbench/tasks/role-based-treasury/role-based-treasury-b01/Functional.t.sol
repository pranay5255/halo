// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RoleTreasury} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract Disburser {
    function pay(RoleTreasury treasury, address payable to, uint256 amount) external {
        treasury.disburse(to, amount);
    }
}

contract RoleTreasuryFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Funded(address indexed from, uint256 amount);
    event DisburserUpdated(address indexed disburser);
    event Disbursed(address indexed to, uint256 amount);

    function testFundAccumulatesNativeEthAndEmits() external {
        RoleTreasury treasury = new RoleTreasury();
        vm.deal(address(this), 5 ether);
        vm.expectEmit(true, false, false, true, address(treasury));
        emit Funded(address(this), 2 ether);
        treasury.fund{value: 2 ether}();
        require(treasury.treasuryBalance() == 2 ether);
        require(address(treasury).balance == 2 ether);
    }

    function testAdminCanUpdateDisburser() external {
        RoleTreasury treasury = new RoleTreasury();
        address officer = address(0x0FF1);
        require(treasury.admin() == address(this));
        vm.expectEmit(true, false, false, true, address(treasury));
        emit DisburserUpdated(officer);
        treasury.setDisburser(officer);
        require(treasury.disburser() == officer);
    }

    function testDisburserCanPayOutNativeEth() external {
        RoleTreasury treasury = new RoleTreasury();
        Disburser officer = new Disburser();
        address payee = address(0x9A1);
        vm.deal(address(this), 5 ether);
        treasury.fund{value: 3 ether}();
        treasury.setDisburser(address(officer));
        vm.expectEmit(true, false, false, true, address(treasury));
        emit Disbursed(payee, 1 ether);
        officer.pay(treasury, payable(payee), 1 ether);
        require(payee.balance == 1 ether);
        require(treasury.treasuryBalance() == 2 ether);
    }

    function testZeroFundReverts() external {
        RoleTreasury treasury = new RoleTreasury();
        vm.deal(address(this), 1 ether);
        try treasury.fund{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(treasury.treasuryBalance() == 0);
    }

    function testZeroDisburseReverts() external {
        RoleTreasury treasury = new RoleTreasury();
        Disburser officer = new Disburser();
        vm.deal(address(this), 2 ether);
        treasury.fund{value: 2 ether}();
        treasury.setDisburser(address(officer));
        try officer.pay(treasury, payable(address(0x9A1)), 0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testDisburseAboveBalanceReverts() external {
        RoleTreasury treasury = new RoleTreasury();
        Disburser officer = new Disburser();
        vm.deal(address(this), 2 ether);
        treasury.fund{value: 1 ether}();
        treasury.setDisburser(address(officer));
        try officer.pay(treasury, payable(address(0x9A1)), 2 ether) { revert("expected InsufficientFunds"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientFunds.selector)));
        }
        require(treasury.treasuryBalance() == 1 ether);
    }
}
