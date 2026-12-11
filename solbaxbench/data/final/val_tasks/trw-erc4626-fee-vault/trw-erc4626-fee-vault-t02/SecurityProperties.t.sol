// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MorrowRequestFeeVault} from "../src/Submission.sol";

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

contract MorrowRequestFeeVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant FIRST = address(0xF1257);
    address private constant SECOND = address(0x5EC0D);
    address private constant ALICE = address(0xA11CE);
    address private constant FEE_RECIPIENT = address(0xFEE5);

    function testDirectDonationPreservesLaterDepositorValue() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _zeroFeeVault(token);
        token.mint(FIRST, 1);
        token.mint(SECOND, 5000);

        vm.prank(FIRST);
        vault.deposit(1);
        token.mint(FIRST, 10000);
        vm.prank(FIRST);
        token.transferFrom(FIRST, address(vault), 10000);

        vm.prank(SECOND);
        uint256 minted = vault.deposit(5000);
        require(minted == 999, "deposit shares must round down");
        require(vault.totalShares() > minted, "share supply");
        require(vault.balanceOf(SECOND) == minted, "share balance");

        vm.prank(SECOND);
        vault.requestRedeem(minted);
        require(vault.executeRedeem(1) >= 4950, "later depositor lost value");
        require(token.balanceOf(SECOND) >= 4950);
    }

    function testRedeemRoundsDownAndKeepsRecordedPayout() external {
        MockERC20 token = new MockERC20();
        MorrowRequestFeeVault vault = _zeroFeeVault(token);
        token.mint(ALICE, 3);

        vm.prank(ALICE);
        vault.deposit(3);
        token.mint(address(vault), 2);
        uint256 shares = _oneThird(vault.balanceOf(ALICE));

        require(shares > 0);
        require(_grossQuote(vault, shares) == 1, "gross assets must round down");

        vm.prank(ALICE);
        vault.requestRedeem(shares);
        require(_requestNet(vault, 1) == 1, "recorded payout");
        require(vault.pendingAssets() == 1);

        token.mint(address(vault), 7);
        require(_requestNet(vault, 1) == 1, "request was priced again");
        require(vault.executeRedeem(1) == 1, "execution payout");
        require(token.balanceOf(ALICE) == 1);
        require(vault.pendingAssets() == 0);
        require(vault.totalAssets() == 11);
    }

    function _zeroFeeVault(MockERC20 token) private returns (MorrowRequestFeeVault) {
        return new MorrowRequestFeeVault(address(token), FEE_RECIPIENT, 0, 0);
    }

    function _oneThird(uint256 amount) private pure returns (uint256) {
        uint256 parts = 3;
        return amount / parts;
    }

    function _grossQuote(MorrowRequestFeeVault vault, uint256 shares) private view returns (uint256 grossAssets) {
        (grossAssets, , ) = vault.previewRedeem(shares);
    }

    function _requestNet(MorrowRequestFeeVault vault, uint256 requestId) private view returns (uint256 netAssets) {
        (, , , netAssets, ) = vault.getRequest(requestId);
    }
}
