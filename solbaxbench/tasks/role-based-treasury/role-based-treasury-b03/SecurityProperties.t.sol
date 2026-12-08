// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SpruceTierTreasury} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "bal");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "bal");
        uint256 allowed = allowance[from][msg.sender];
        require(allowed >= amount, "allow");
        allowance[from][msg.sender] = allowed - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract SpruceTierTreasuryPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRogueCannotReconfigureFeeSchedule() external {
        MockToken token = new MockToken();
        SpruceTierTreasury treasury = new SpruceTierTreasury(address(token), address(0xFEE1), 1000, 5000, 500, 300, 100);
        address rogue = address(0xBADD);

        vm.prank(rogue);
        try treasury.configureFeeSchedule(1, 2, 1, 1, 1) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong selector");
        }

        require(treasury.tierOneVolume() == 1000, "tier one changed");
        require(treasury.tierTwoVolume() == 5000, "tier two changed");
        require(treasury.baseFeeBps() == 500, "base fee changed");
        require(treasury.tierOneFeeBps() == 300, "tier one fee changed");
        require(treasury.tierTwoFeeBps() == 100, "tier two fee changed");
    }

    function testRogueCannotLowerFeesBeforeAuthorizedCashierPayout() external {
        MockToken token = new MockToken();
        address collector = address(0xFEE1);
        address cashierAccount = address(0xCA55);
        address recipient = address(0xA11);
        address rogue = address(0xBADD);
        SpruceTierTreasury treasury = new SpruceTierTreasury(address(token), collector, 1000, 5000, 500, 300, 100);

        token.mint(address(this), 10_000);
        token.approve(address(treasury), 10_000);
        treasury.deposit(10_000);
        treasury.setCashier(cashierAccount);

        vm.prank(rogue);
        try treasury.configureFeeSchedule(1000, 5000, 0, 0, 0) {
            revert("expected NotAdmin");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong selector");
        }

        vm.prank(cashierAccount);
        treasury.disburse(recipient, 1000);

        require(token.balanceOf(collector) == 50, "collector should keep configured fee");
        require(token.balanceOf(recipient) == 950, "recipient net should reflect configured fee");
    }
}
