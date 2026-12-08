// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {NectarTierShareVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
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

contract NectarTierShareVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 assets, uint256 fee, uint256 shares);
    event Redeemed(address indexed account, uint256 shares, uint256 assets);

    function testDepositMintsSharesPullsAssetsAndEmits() external {
        MockERC20 token = new MockERC20();
        address sink = address(0x51A7);
        NectarTierShareVault vault = new NectarTierShareVault(address(token), sink);
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        uint256 expectedShares = vault.convertToShares(400);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(alice, 400, 0, expectedShares);
        uint256 minted = vault.deposit(400);
        require(minted == expectedShares);
        require(minted > 0);
        require(vault.balanceOf(alice) == minted);
        require(vault.totalShares() == minted);
        require(token.balanceOf(address(vault)) == 400);
        require(vault.totalAssets() == 400);
        require(token.balanceOf(alice) == 600);
        require(vault.asset() == address(token));
        require(vault.feeSink() == sink);
    }

    function testTieredFeeScheduleBoundaries() external {
        MockERC20 token = new MockERC20();
        NectarTierShareVault vault = new NectarTierShareVault(address(token), address(0x51A7));
        require(vault.feeBps(0) == 0);
        require(vault.feeBps(999) == 0);
        require(vault.feeBps(1000) == 10);
        require(vault.feeBps(999999) == 10);
        require(vault.feeBps(1000000) == 25);
    }

    function testTierOneDepositChargesFeeToSink() external {
        MockERC20 token = new MockERC20();
        address sink = address(0x51A7);
        NectarTierShareVault vault = new NectarTierShareVault(address(token), sink);
        address alice = address(0xA11CE0);
        token.mint(alice, 5000);
        vm.prank(alice);
        uint256 minted = vault.deposit(2000);
        require(minted > 0);
        require(token.balanceOf(sink) == 2, "fee of 10 bps on 2000 should be 2");
        require(token.balanceOf(address(vault)) == 1998, "vault keeps assets minus fee");
        require(vault.balanceOf(alice) == minted);
    }

    function testRedeemAllReturnsNetAssetValueAndEmits() external {
        MockERC20 token = new MockERC20();
        NectarTierShareVault vault = new NectarTierShareVault(address(token), address(0x51A7));
        address alice = address(0xA11CE0);
        token.mint(alice, 1000);
        vm.prank(alice);
        uint256 minted = vault.deposit(400);
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Redeemed(alice, minted, 400);
        uint256 assets = vault.redeem(minted);
        require(assets == 400, "full redemption returned less than deposited");
        require(vault.balanceOf(alice) == 0);
        require(vault.totalShares() == 0);
        require(token.balanceOf(alice) == 1000);
    }

    function testMultipleActorsShareProportionally() external {
        MockERC20 token = new MockERC20();
        NectarTierShareVault vault = new NectarTierShareVault(address(token), address(0x51A7));
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0);
        token.mint(alice, 1000);
        token.mint(bob, 1000);
        vm.prank(alice);
        uint256 mintedA = vault.deposit(400);
        vm.prank(bob);
        uint256 mintedB = vault.deposit(400);
        require(mintedA == mintedB, "equal deposits at same rate must mint equal shares");
        require(vault.totalShares() == mintedA + mintedB);
        require(vault.totalAssets() == 800);
        vm.prank(bob);
        uint256 assetsB = vault.redeem(mintedB);
        require(assetsB == 400, "second depositor redeeming all must get back deposit");
        require(vault.balanceOf(bob) == 0);
        require(vault.balanceOf(alice) == mintedA);
    }

    function testConvertToSharesPositiveOnEmptyVault() external {
        MockERC20 token = new MockERC20();
        NectarTierShareVault vault = new NectarTierShareVault(address(token), address(0x51A7));
        require(vault.convertToShares(400) > 0);
        require(vault.totalShares() == 0 && vault.totalAssets() == 0);
    }

    function testZeroDepositReverts() external {
        MockERC20 token = new MockERC20();
        NectarTierShareVault vault = new NectarTierShareVault(address(token), address(0x51A7));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        try vault.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(vault.totalShares() == 0);
    }

    function testZeroRedeemReverts() external {
        MockERC20 token = new MockERC20();
        NectarTierShareVault vault = new NectarTierShareVault(address(token), address(0x51A7));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        vault.deposit(100);
        vm.prank(alice);
        try vault.redeem(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testRedeemAboveSharesReverts() external {
        MockERC20 token = new MockERC20();
        NectarTierShareVault vault = new NectarTierShareVault(address(token), address(0x51A7));
        address alice = address(0xA11CE0);
        token.mint(alice, 100);
        vm.prank(alice);
        vault.deposit(100);
        vm.prank(alice);
        try vault.redeem(1 ether) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(vault.balanceOf(alice) > 0);
    }

    function testZeroAddressConstructorReverts() external {
        MockERC20 token = new MockERC20();
        try new NectarTierShareVault(address(0), address(0x51A7)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
        try new NectarTierShareVault(address(token), address(0)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }
}
