// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PloverQuoteBook} from "../src/Submission.sol";

interface Vm {
    function expectRevert(bytes4 selector) external;
}

contract DecliningToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public decline;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function setDecline(bool value) external { decline = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (decline) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract PropertyFeed {
    function price() external pure returns (uint256) { return 1e18; }
}

contract PloverQuoteBookPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFalseWithdrawalPreservesCredit() external {
        DecliningToken base = new DecliningToken();
        DecliningToken quote = new DecliningToken();
        PropertyFeed feed = new PropertyFeed();
        PloverQuoteBook book = new PloverQuoteBook(address(base), address(quote), address(feed));
        base.mint(address(this), 50);
        base.approve(address(book), 50);
        book.deposit(true, 50);
        base.setDecline(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        book.withdraw(true, 20);
        require(book.balanceOf(address(this), true) == 50);
        require(base.balanceOf(address(book)) == 50);
        require(base.balanceOf(address(this)) == 0);
    }
}
