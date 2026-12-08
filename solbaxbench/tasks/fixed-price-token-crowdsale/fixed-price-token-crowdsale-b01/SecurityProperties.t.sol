// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {LarkspurCrowdSale} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract MockToken {
    mapping(address => uint256) private balances;

    constructor(uint256 supply) {
        balances[msg.sender] = supply;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balances[msg.sender] >= amount, "insufficient token balance");
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract LarkspurCrowdSalePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _deploy() internal returns (MockToken token, LarkspurCrowdSale sale) {
        token = new MockToken(1000 ether);
        sale = new LarkspurCrowdSale(IERC20(address(token)), 1 ether, 2 ether, 10 ether);
        require(token.transfer(address(sale), 500 ether), "token funding failed");
    }

    function testUnprivilegedCallerCannotChangePerAccountCap() external {
        (, LarkspurCrowdSale sale) = _deploy();
        address rogue = address(0xBAD);
        uint256 originalCap = sale.perAccountCap();

        vm.prank(rogue);
        try sale.setPerAccountCap(1) {
            revert("cap changed by unprivileged caller");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong error");
        }

        require(sale.perAccountCap() == originalCap, "per-account cap changed");
    }

    function testUnprivilegedCallerCannotWithdrawProceeds() external {
        (, LarkspurCrowdSale sale) = _deploy();
        vm.deal(address(this), 5 ether);
        sale.contribute{value: 1 ether}();
        address rogue = address(0xBAD);

        vm.prank(rogue);
        try sale.withdrawProceeds(payable(rogue), 1 ether) {
            revert("proceeds withdrawn by unprivileged caller");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)), "wrong error");
        }

        require(address(sale).balance == 1 ether, "proceeds moved");
    }
}
