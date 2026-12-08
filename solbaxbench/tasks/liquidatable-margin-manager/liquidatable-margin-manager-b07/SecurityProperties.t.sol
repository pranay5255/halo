// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RillMarginExchange} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transfer(address to, uint256 amount) external returns (bool) {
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

contract RillMarginExchangePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testBorrowCannotNarrowDebtToZero() external {
        PropertyToken collateral = new PropertyToken();
        PropertyToken debt = new PropertyToken();
        PropertyFeed feed = new PropertyFeed();
        RillMarginExchange market = new RillMarginExchange(address(collateral), address(debt), address(feed));
        uint256 amount = uint256(1) << 128;
        debt.mint(address(market), amount);
        address borrower = address(0xBEEF);
        vm.expectRevert(IContract.DebtLimit.selector);
        vm.prank(borrower);
        market.borrow(amount);
        (uint256 c, uint128 d) = market.position(borrower);
        require(c == 0 && d == 0);
        require(debt.balanceOf(borrower) == 0 && debt.balanceOf(address(market)) == amount);
    }
}
