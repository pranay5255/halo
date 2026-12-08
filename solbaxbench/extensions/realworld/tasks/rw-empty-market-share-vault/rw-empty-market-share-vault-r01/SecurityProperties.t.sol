// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {HazelShareVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract HazelShareVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testDirectDonationCannotDiluteSecondDepositor() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        address first = address(0xF1257A);
        address second = address(0x5EC0D);
        token.mint(first, 1);
        token.mint(second, 5000);

        vm.prank(first);
        vault.requestDeposit(1);
        vm.prank(first);
        vault.executeDeposit();

        token.mint(address(vault), 10000);

        vm.prank(second);
        vault.requestDeposit(5000);
        vm.prank(second);
        uint256 minted = vault.executeDeposit();
        require(minted > 0, "second depositor minted zero shares");

        vm.prank(second);
        vault.requestRedeem(minted);
        vm.prank(second);
        uint256 assets = vault.executeRedeem();
        require(assets >= 5000 * 99 / 100, "second depositor lost deposited value");
    }

    function testDirectDonationDoesNotInflateFirstDepositorRedemption() external {
        MockERC20 token = new MockERC20();
        HazelShareVault vault = new HazelShareVault(address(token));
        address first = address(0xF1257A);
        token.mint(first, 1);

        vm.prank(first);
        vault.requestDeposit(1);
        vm.prank(first);
        uint256 minted = vault.executeDeposit();
        require(minted == 1);

        token.mint(address(vault), 10000);

        vm.prank(first);
        vault.requestRedeem(minted);
        vm.prank(first);
        uint256 assets = vault.executeRedeem();
        require(assets <= 1, "first depositor extracted donated value");
    }
}
