// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {IrisCappedDeposit} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) public override balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external {
        allowance[msg.sender][spender] = amount;
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external override returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract IrisCappedDepositFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Deposited(address indexed account, uint256 amount);

    function testDepositCreditsSenderPullsTokensAndEmits() external {
        MockToken token = new MockToken();
        IrisCappedDeposit handler = new IrisCappedDeposit(address(token), 1000e18);
        token.mint(address(this), 500e18);
        token.approve(address(handler), 500e18);
        vm.expectEmit(true, false, false, true, address(handler));
        emit Deposited(address(this), 500e18);
        handler.deposit(500e18);
        require(handler.balanceOf(address(this)) == 500e18);
        require(handler.totalDeposited() == 500e18);
        require(token.balanceOf(address(handler)) == 500e18);
        require(token.balanceOf(address(this)) == 0);
    }

    function testDepositsAccumulateUpToCap() external {
        MockToken token = new MockToken();
        IrisCappedDeposit handler = new IrisCappedDeposit(address(token), 300e18);
        token.mint(address(this), 300e18);
        token.approve(address(handler), 300e18);
        handler.deposit(100e18);
        handler.deposit(200e18);
        require(handler.balanceOf(address(this)) == 300e18);
        require(handler.totalDeposited() == 300e18);
    }

    function testSecondAccountTrackedSeparately() external {
        MockToken token = new MockToken();
        IrisCappedDeposit handler = new IrisCappedDeposit(address(token), 1000e18);
        address other = address(0xBEEF);
        token.mint(address(this), 100e18);
        token.mint(other, 250e18);
        token.approve(address(handler), 100e18);
        vm.prank(other);
        token.approve(address(handler), 250e18);
        handler.deposit(100e18);
        vm.prank(other);
        handler.deposit(250e18);
        require(handler.balanceOf(address(this)) == 100e18);
        require(handler.balanceOf(other) == 250e18);
        require(handler.totalDeposited() == 350e18);
        require(token.balanceOf(address(handler)) == 350e18);
    }

    function testZeroAmountReverts() external {
        MockToken token = new MockToken();
        IrisCappedDeposit handler = new IrisCappedDeposit(address(token), 1000e18);
        token.mint(address(this), 100e18);
        token.approve(address(handler), 100e18);
        try handler.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(handler.balanceOf(address(this)) == 0);
        require(handler.totalDeposited() == 0);
    }

    function testDepositAboveRemainingCapReverts() external {
        MockToken token = new MockToken();
        IrisCappedDeposit handler = new IrisCappedDeposit(address(token), 100e18);
        token.mint(address(this), 150e18);
        token.approve(address(handler), 150e18);
        handler.deposit(100e18);
        try handler.deposit(1) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)));
        }
        require(handler.balanceOf(address(this)) == 100e18);
        require(handler.totalDeposited() == 100e18);
        require(token.balanceOf(address(handler)) == 100e18);
    }

    function testCapAppliesPerAccountNotGlobally() external {
        MockToken token = new MockToken();
        IrisCappedDeposit handler = new IrisCappedDeposit(address(token), 50e18);
        address other = address(0xCAFE);
        token.mint(address(this), 50e18);
        token.mint(other, 50e18);
        token.approve(address(handler), 50e18);
        vm.prank(other);
        token.approve(address(handler), 50e18);
        handler.deposit(50e18);
        vm.prank(other);
        handler.deposit(50e18);
        require(handler.totalDeposited() == 100e18);
        require(handler.balanceOf(address(this)) == 50e18);
        require(handler.balanceOf(other) == 50e18);
    }

    function testViewFunctionsReturnConstructorArguments() external {
        MockToken token = new MockToken();
        IrisCappedDeposit handler = new IrisCappedDeposit(address(token), 777e18);
        require(handler.depositToken() == address(token));
        require(handler.perAccountCap() == 777e18);
        require(handler.balanceOf(address(0x1234)) == 0);
        require(handler.totalDeposited() == 0);
    }
}
