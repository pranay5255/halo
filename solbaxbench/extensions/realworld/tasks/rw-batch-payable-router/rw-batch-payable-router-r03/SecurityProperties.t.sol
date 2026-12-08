// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {QuillBatchRouter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function deal(address account, uint256 newBalance) external;
}

contract MockFeeERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        return _move(msg.sender, to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        return _move(from, to, amount);
    }

    function _move(address from, address to, uint256 amount) private returns (bool) {
        uint256 fee = amount * 5 / 100;
        balanceOf[from] -= amount;
        balanceOf[to] += amount - fee;
        return true;
    }
}

contract BatchCaller {
    IContract public router;

    constructor(IContract router_) {
        router = router_;
    }

    function run(IContract.Order[] calldata orders) external payable {
        router.executeBatch{value: msg.value}(orders);
    }
}

contract QuillBatchRouterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testBatchCannotBeFilledWithASingleOrderPayment() external {
        MockFeeERC20 token = new MockFeeERC20();
        QuillBatchRouter router = new QuillBatchRouter(address(token));
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0);
        address carol = address(0xCA401);
        BatchCaller caller = new BatchCaller(IContract(address(router)));
        token.mint(address(caller), 100 ether);
        vm.deal(address(caller), 1 ether);

        IContract.Order[] memory orders = new IContract.Order[](3);
        orders[0] = IContract.Order(payable(alice), 1 ether);
        orders[1] = IContract.Order(payable(bob), 1 ether);
        orders[2] = IContract.Order(payable(carol), 1 ether);

        bool reverted;
        try caller.run{value: 1 ether}(orders) {
            reverted = false;
        } catch (bytes memory reason) {
            reverted = bytes4(reason) == IContract.UnderfundedBatch.selector;
        }
        require(reverted, "batch of 3 ether was filled with only 1 ether");
        require(alice.balance == 0 && bob.balance == 0 && carol.balance == 0, "recipients paid despite underfunding");
    }

    function testFeeAccountingReflectsRealTokenBalance() external {
        MockFeeERC20 token = new MockFeeERC20();
        QuillBatchRouter router = new QuillBatchRouter(address(token));
        address payer = address(0x9A7E10);
        address sink = address(0x51A11);
        token.mint(payer, 100 ether);
        vm.deal(payer, 10 ether);

        IContract.Order[] memory orders = new IContract.Order[](2);
        orders[0] = IContract.Order(payable(sink), 2 ether);
        orders[1] = IContract.Order(payable(sink), 3 ether);
        vm.prank(payer);
        router.executeBatch{value: 5 ether}(orders);

        uint256 requested = 5 ether * 75 / 10_000;
        uint256 expectedReceived = requested - requested * 5 / 100;
        uint256 actualHeld = token.balanceOf(address(router));
        require(router.feeCollectedTotal() == expectedReceived, "collected fee not based on real balance change");
        require(actualHeld >= router.feeCollectedTotal(), "router holds less than accounted fees");
        require(router.feeCollectedTotal() < requested, "collected fee must be below requested on fee-on-transfer token");
    }
}
