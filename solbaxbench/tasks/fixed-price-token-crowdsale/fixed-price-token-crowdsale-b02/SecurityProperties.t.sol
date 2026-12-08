// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BirchPendingTokenSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

contract PropertySaleToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract BirchSalePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    receive() external payable {}

    function testFractionalQuoteIsRoundedUpAndEnforced() external {
        PropertySaleToken token = new PropertySaleToken();
        BirchPendingTokenSale sale = new BirchPendingTokenSale(address(token), 20, 5, 3);
        token.mint(address(sale), 20);
        address buyer = address(0xBEEF);
        vm.deal(buyer, 10);
        vm.prank(buyer);
        sale.request(2);
        (uint256 amount, uint256 quote) = IContract(address(sale)).requestOf(buyer);
        require(amount == 2 && quote == 4, "quote must round up");
        vm.prank(buyer);
        sale.execute{value: 4}();
        require(token.balanceOf(buyer) == 2);
    }

    function testSmallRequestNeverHasZeroQuote() external {
        PropertySaleToken token = new PropertySaleToken();
        BirchPendingTokenSale sale = new BirchPendingTokenSale(address(token), 10, 1, 10);
        vm.prank(address(0xCAFE));
        sale.request(1);
        (uint256 amount, uint256 quote) = sale.requestOf(address(0xCAFE));
        require(amount == 1 && quote == 1, "positive fractional cost must be charged");
    }
}
