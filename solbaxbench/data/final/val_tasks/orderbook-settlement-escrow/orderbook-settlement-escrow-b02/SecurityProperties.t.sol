// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HearthFillEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

contract FillFalseToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transfer(address, uint256) external pure returns (bool) { return false; }
}

contract HearthFillPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFalseTokenResultKeepsFillPendingAndFundsUncredited() external {
        HearthFillEscrow escrow = new HearthFillEscrow();
        FillFalseToken token = new FillFalseToken();
        address seller = address(0xA11CE);
        address buyer = address(0xB0B);
        token.mint(seller, 5);
        vm.prank(seller);
        token.approve(address(escrow), 5);
        vm.prank(seller);
        escrow.createOrder(address(token), 5, 3);
        vm.deal(buyer, 6);
        vm.prank(buyer);
        escrow.requestFill{value: 6}(1, 2);
        bool reverted;
        try escrow.executeFill(1) {} catch (bytes memory reason) {
            reverted = true;
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)));
        }
        require(reverted, "false transfer accepted");
        (,,, bool pending) = escrow.request(1);
        require(pending && escrow.creditOf(seller) == 0);
        require(token.balanceOf(buyer) == 0 && token.balanceOf(address(escrow)) == 5);
        vm.prank(buyer);
        escrow.cancelFill(1);
        require(escrow.creditOf(buyer) == 6);
        (,, uint256 available,) = escrow.order(1);
        require(available == 5);
    }
}
