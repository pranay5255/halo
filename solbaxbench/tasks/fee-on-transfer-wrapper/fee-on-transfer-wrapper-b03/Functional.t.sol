// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TieredParcelWrapper} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    bool public failTransfer;
    bool public failTransferFrom;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function setFailTransfer(bool value) external {
        failTransfer = value;
    }

    function setFailTransferFrom(bool value) external {
        failTransferFrom = value;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfer) {
            return false;
        }
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransferFrom) {
            return false;
        }
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract TieredParcelWrapperFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Wrapped(address indexed caller, address indexed recipient, uint256 requestedAmount, uint256 mintedUnits);
    event Unwrapped(address indexed caller, address indexed recipient, uint256 burnedUnits, uint256 assetAmount);

    function testWrapForSelfMintsUnitsAndMovesTokens() external {
        MockERC20 token = new MockERC20();
        TieredParcelWrapper wrapper = new TieredParcelWrapper(address(token));
        address alice = address(0xA11CE);

        token.mint(alice, 500);

        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(wrapper));
        emit Wrapped(alice, alice, 120, 120);
        wrapper.wrapFor(alice, 120);

        require(wrapper.unitBalance(alice) == 120, "alice units");
        require(wrapper.totalUnits() == 120, "total units");
        require(token.balanceOf(address(wrapper)) == 120, "wrapper token bal");
        require(token.balanceOf(alice) == 380, "alice token bal");
        require(wrapper.asset() == address(token), "asset addr");
    }

    function testWrapForOtherRecipientCreditsRecipient() external {
        MockERC20 token = new MockERC20();
        TieredParcelWrapper wrapper = new TieredParcelWrapper(address(token));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        token.mint(alice, 300);

        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(wrapper));
        emit Wrapped(alice, bob, 75, 75);
        wrapper.wrapFor(bob, 75);

        require(wrapper.unitBalance(alice) == 0, "alice should not be credited");
        require(wrapper.unitBalance(bob) == 75, "bob units");
        require(wrapper.totalUnits() == 75, "total units");
        require(token.balanceOf(address(wrapper)) == 75, "wrapper token bal");
    }

    function testMultipleActorsWrapAndUnwrapIndependently() external {
        MockERC20 token = new MockERC20();
        TieredParcelWrapper wrapper = new TieredParcelWrapper(address(token));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        address carol = address(0xCA401);

        token.mint(alice, 200);
        token.mint(bob, 150);

        vm.prank(alice);
        wrapper.wrapFor(alice, 90);
        vm.prank(bob);
        wrapper.wrapFor(bob, 60);

        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(wrapper));
        emit Unwrapped(alice, carol, 30, 30);
        wrapper.unwrapTo(carol, 30);

        require(wrapper.unitBalance(alice) == 60, "alice units");
        require(wrapper.unitBalance(bob) == 60, "bob units");
        require(wrapper.totalUnits() == 120, "total units");
        require(token.balanceOf(carol) == 30, "carol tokens");
        require(token.balanceOf(address(wrapper)) == 120, "wrapper token bal");
    }

    function testZeroAmountWrapReverts() external {
        MockERC20 token = new MockERC20();
        TieredParcelWrapper wrapper = new TieredParcelWrapper(address(token));
        address alice = address(0xA11CE);

        token.mint(alice, 10);

        vm.prank(alice);
        try wrapper.wrapFor(alice, 0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)),
                "wrong error"
            );
        }
    }

    function testZeroRecipientWrapReverts() external {
        MockERC20 token = new MockERC20();
        TieredParcelWrapper wrapper = new TieredParcelWrapper(address(token));
        address alice = address(0xA11CE);

        token.mint(alice, 10);

        vm.prank(alice);
        try wrapper.wrapFor(address(0), 5) {
            revert("expected ZeroAddress");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)),
                "wrong error"
            );
        }
    }

    function testUnwrapTooManyUnitsReverts() external {
        MockERC20 token = new MockERC20();
        TieredParcelWrapper wrapper = new TieredParcelWrapper(address(token));
        address alice = address(0xA11CE);

        token.mint(alice, 40);
        vm.prank(alice);
        wrapper.wrapFor(alice, 40);

        vm.prank(alice);
        try wrapper.unwrapTo(alice, 41) {
            revert("expected UnitsTooLow");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnitsTooLow.selector)),
                "wrong error"
            );
        }

        require(wrapper.unitBalance(alice) == 40, "units changed");
        require(wrapper.totalUnits() == 40, "total changed");
    }

    function testTransferFailuresRevertWithExactSelectors() external {
        MockERC20 token = new MockERC20();
        TieredParcelWrapper wrapper = new TieredParcelWrapper(address(token));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        token.mint(alice, 100);
        token.setFailTransferFrom(true);

        vm.prank(alice);
        try wrapper.wrapFor(alice, 10) {
            revert("expected TransferFailed on wrap");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)),
                "wrong wrap error"
            );
        }

        token.setFailTransferFrom(false);
        vm.prank(alice);
        wrapper.wrapFor(alice, 25);

        token.setFailTransfer(true);
        vm.prank(alice);
        try wrapper.unwrapTo(bob, 5) {
            revert("expected TransferFailed on unwrap");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)),
                "wrong unwrap error"
            );
        }
    }
}
