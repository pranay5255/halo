// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TopazOperatorTokenSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

contract SalePropertyToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract TopazSalePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testQuoteKeepsFractionalPriceContribution() external {
        SalePropertyToken token = new SalePropertyToken();
        TopazOperatorTokenSale sale = new TopazOperatorTokenSale(address(token), address(this), 10, 10000);
        require(sale.quote(11) == 1100, "quote loses fractional contribution");
        require(sale.quote(5) == 500, "quote loses sub-price payment");
    }

    function testPurchaseDeliversFullFloorConversion() external {
        SalePropertyToken token = new SalePropertyToken();
        TopazOperatorTokenSale sale = new TopazOperatorTokenSale(address(token), address(this), 10, 10000);
        token.mint(address(sale), 10000);
        sale.setOpen(true);
        address buyer = address(0xBEEF);
        vm.deal(buyer, 11);
        vm.prank(buyer);
        sale.buy{value: 11}();
        require(token.balanceOf(buyer) == 1100, "incorrect token delivery");
        (uint256 sold, uint256 proceeds) = sale.totals();
        require(sold == 1100 && proceeds == 11, "incorrect sale accounting");
    }
}
