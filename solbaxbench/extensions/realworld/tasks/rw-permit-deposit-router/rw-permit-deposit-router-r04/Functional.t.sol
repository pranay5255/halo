// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuartzPermitDepositRouter} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 revertData) external;
}

contract MockPermitToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function permit(address owner, address spender, uint256 value, uint256, uint8, bytes32, bytes32) external returns (bool) {
        allowance[owner][spender] = value;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(allowance[from][msg.sender] >= amount, "allowance");
        require(balanceOf[from] >= amount, "balance");
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract QuartzPermitDepositRouterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event DepositRequested(uint256 indexed requestId, address indexed user, address indexed token, uint256 amount, uint256 executeAfter);
    event DepositExecuted(uint256 indexed requestId, address indexed user, address indexed token, uint256 amount);

    function _request(QuartzPermitDepositRouter router, address user, address token, uint256 amount) internal returns (uint256) {
        return router.requestDeposit(user, token, amount, block.timestamp + 1000, 27, bytes32(uint256(1)), bytes32(uint256(2)));
    }

    function testRequestEmitsAndStoresFields() external {
        QuartzPermitDepositRouter router = new QuartzPermitDepositRouter();
        MockPermitToken token = new MockPermitToken();
        uint256 ts = block.timestamp;
        vm.expectEmit(true, true, true, true, address(router));
        emit DepositRequested(0, address(this), address(token), 100, ts + 1 days);
        uint256 id = _request(router, address(this), address(token), 100);
        require(id == 0);
        (address user, address tok, uint256 amount, uint256 deadline, uint256 executeAfter, bool executed) = router.getRequest(id);
        require(user == address(this));
        require(tok == address(token));
        require(amount == 100);
        require(deadline == ts + 1000);
        require(executeAfter == ts + 1 days);
        require(!executed);
        require(router.DELAY() == 1 days);
    }

    function testExecuteBeforeDelayReverts() external {
        QuartzPermitDepositRouter router = new QuartzPermitDepositRouter();
        MockPermitToken token = new MockPermitToken();
        uint256 id = _request(router, address(this), address(token), 100);
        vm.expectRevert(IContract.NotReady.selector);
        router.executeDeposit(id);
    }

    function testExecuteAfterDelayCreditsVaultAndEmits() external {
        QuartzPermitDepositRouter router = new QuartzPermitDepositRouter();
        MockPermitToken token = new MockPermitToken();
        token.mint(address(this), 100);
        uint256 id = _request(router, address(this), address(token), 100);
        (,,,, uint256 executeAfter,) = router.getRequest(id);
        vm.warp(executeAfter);
        vm.expectEmit(true, true, true, true, address(router));
        emit DepositExecuted(id, address(this), address(token), 100);
        router.executeDeposit(id);
        require(router.balanceOf(address(token), address(this)) == 100);
        require(router.totalDeposited(address(token)) == 100);
        require(token.balanceOf(address(router)) == 100);
        (,,,,, bool executed) = router.getRequest(id);
        require(executed);
    }

    function testMultipleUsersAreTrackedSeparately() external {
        QuartzPermitDepositRouter router = new QuartzPermitDepositRouter();
        MockPermitToken token = new MockPermitToken();
        address other = address(0xBEEF);
        token.mint(address(this), 50);
        token.mint(other, 70);
        uint256 idA = _request(router, address(this), address(token), 50);
        vm.prank(other);
        uint256 idB = router.requestDeposit(other, address(token), 70, block.timestamp + 1000, 27, bytes32(uint256(3)), bytes32(uint256(4)));
        (,,,, uint256 executeAfter,) = router.getRequest(idA);
        vm.warp(executeAfter);
        router.executeDeposit(idA);
        router.executeDeposit(idB);
        require(router.balanceOf(address(token), address(this)) == 50);
        require(router.balanceOf(address(token), other) == 70);
        require(router.totalDeposited(address(token)) == 120);
    }

    function testDoubleExecutionReverts() external {
        QuartzPermitDepositRouter router = new QuartzPermitDepositRouter();
        MockPermitToken token = new MockPermitToken();
        token.mint(address(this), 10);
        uint256 id = _request(router, address(this), address(token), 10);
        (,,,, uint256 executeAfter,) = router.getRequest(id);
        vm.warp(executeAfter);
        router.executeDeposit(id);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        router.executeDeposit(id);
    }

    function testUnknownRequestReverts() external {
        QuartzPermitDepositRouter router = new QuartzPermitDepositRouter();
        vm.expectRevert(IContract.UnknownRequest.selector);
        router.executeDeposit(999);
    }

    function testZeroAddressAndZeroAmountRevert() external {
        QuartzPermitDepositRouter router = new QuartzPermitDepositRouter();
        MockPermitToken token = new MockPermitToken();
        vm.expectRevert(IContract.ZeroAddress.selector);
        router.requestDeposit(address(0), address(token), 1, block.timestamp + 1, 27, bytes32(uint256(1)), bytes32(uint256(2)));
        vm.expectRevert(IContract.ZeroAddress.selector);
        router.requestDeposit(address(this), address(0), 1, block.timestamp + 1, 27, bytes32(uint256(1)), bytes32(uint256(2)));
        vm.expectRevert(IContract.ZeroAmount.selector);
        router.requestDeposit(address(this), address(token), 0, block.timestamp + 1, 27, bytes32(uint256(1)), bytes32(uint256(2)));
    }
}
