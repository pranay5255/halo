// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {JunctureTierVault} from "../src/Submission.sol";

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

contract JunctureTierVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testDirectDonationDoesNotBlockLaterHighTierDeposit() external {
        MockERC20 token = new MockERC20();
        JunctureTierVault vault = new JunctureTierVault(address(token));
        address first = address(0xF1);
        address second = address(0xF2);

        token.mint(first, 1);
        token.mint(second, 1_000);

        vm.prank(first);
        uint256 firstShares = vault.deposit(1);
        require(firstShares == 1, "first deposit failed");

        token.mint(address(vault), 10_000);

        vm.prank(second);
        uint256 minted = vault.deposit(1_000);
        require(minted > 0, "later depositor minted zero shares");
        require(vault.balanceOf(second) == minted, "shares not credited");
    }

    function testLaterDepositorCanRoundTripMostOfNetValueAfterDonation() external {
        MockERC20 token = new MockERC20();
        JunctureTierVault vault = new JunctureTierVault(address(token));
        address first = address(0xA71);
        address second = address(0xB72);

        token.mint(first, 1);
        token.mint(second, 1_000);

        vm.prank(first);
        vault.deposit(1);

        token.mint(address(vault), 10_000);

        vm.prank(second);
        uint256 minted = vault.deposit(1_000);
        require(minted > 0, "should mint positive shares");

        vm.prank(second);
        uint256 assetsOut = vault.redeem(minted);

        uint256 netDepositAssets = 1_000 - (1_000 * vault.depositFeeBps(1_000) / 10_000);
        require(assetsOut >= netDepositAssets * 95 / 100, "later depositor lost too much value");
    }

    function testPreviewDepositRemainsPositiveAfterDonationSkew() external {
        MockERC20 token = new MockERC20();
        JunctureTierVault vault = new JunctureTierVault(address(token));
        address seed = address(0x11);

        token.mint(seed, 1);
        vm.prank(seed);
        vault.deposit(1);

        token.mint(address(vault), 50_000);

        (uint256 shares, uint256 fee) = vault.previewDeposit(1_000);
        require(fee == 2, "tier fee changed");
        require(shares > 0, "preview should stay positive");
    }
}
