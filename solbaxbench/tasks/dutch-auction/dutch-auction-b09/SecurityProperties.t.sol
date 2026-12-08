// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {UmberShareLotSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract UmberShareLotSalePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testHugeBuyMustRevertWithShareOverflowNotTruncate() external {
        UmberShareLotSale sale = new UmberShareLotSale(1e18, 1e18, 100000, type(uint64).max);
        address buyer = address(0xB070);
        vm.deal(buyer, 1000 ether);
        vm.prank(buyer);
        try sale.buy{value: 100 ether}() {
            require(sale.sharesOf(buyer) == 100 ether, "shares silently truncated");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ShareOverflow.selector)), "wrong revert");
        }
    }

    function testJustAboveUint64MaxMustRevertWithShareOverflow() external {
        UmberShareLotSale sale = new UmberShareLotSale(1e18, 1e18, 100000, type(uint64).max);
        address buyer = address(0xB072);
        uint256 value = uint256(type(uint64).max) + 1;
        vm.deal(buyer, value + 1 ether);
        vm.prank(buyer);
        try sale.buy{value: value}() {
            require(sale.sharesOf(buyer) == value, "shares silently truncated");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ShareOverflow.selector)), "wrong revert");
        }
    }

    function testShareAccountingNeverExceedsDeclaredInventory() external {
        UmberShareLotSale sale = new UmberShareLotSale(1e18, 5e18, 1000, 500);
        address buyer = address(0xB073);
        vm.deal(buyer, 10 ether);
        vm.prank(buyer);
        sale.buy{value: 10 ether}();
        require(sale.sharesOf(buyer) <= sale.totalShares(), "more shares than inventory");
        require(sale.remainingShares() + sale.sharesOf(buyer) == sale.totalShares(), "inventory not conserved");
    }
}
