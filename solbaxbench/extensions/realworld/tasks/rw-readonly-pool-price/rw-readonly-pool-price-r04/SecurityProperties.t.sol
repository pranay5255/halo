// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20} from "../src/IContract.sol";
import {BasaltTimelockPool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract PropMockToken is IERC20 {
    mapping(address => uint256) public override balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transferFrom(address from, address to, uint256 amount) external override returns (bool) {
        if (balanceOf[from] < amount) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
        if (balanceOf[msg.sender] < amount) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract RoguePoolReader {
    BasaltTimelockPool private immutable pool;
    uint256 public observedShareValue;
    uint256 public observedPendingShares;
    uint256 public observedShareBalance;
    bool private reentered;

    constructor(BasaltTimelockPool pool_) {
        pool = pool_;
    }

    function deposit() external payable {
        pool.addLiquidity{value: msg.value}(msg.value);
    }

    function request(uint256 shares) external {
        pool.requestWithdraw(shares);
    }

    function execute() external {
        pool.executeWithdrawal();
    }

    receive() external payable {
        observedShareValue = pool.shareValue();
        (uint256 s, ) = pool.pendingWithdrawal(address(this));
        observedPendingShares = s;
        observedShareBalance = pool.shareBalance(address(this));
        if (!reentered) {
            reentered = true;
            try pool.executeWithdrawal() {} catch {}
        }
    }
}

contract BasaltTimelockPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testWithdrawalCallbackObservesSettledState() external {
        PropMockToken token = new PropMockToken();
        BasaltTimelockPool pool = new BasaltTimelockPool(token);
        address lp = address(0xCAFE);
        vm.deal(lp, 2 ether);
        vm.deal(address(this), 4 ether);
        token.mint(lp, 2e18);
        token.mint(address(this), 2e18);
        vm.prank(lp);
        pool.addLiquidity{value: 2 ether}(2e18);
        pool.addLiquidity{value: 2 ether}(2e18);

        RoguePoolReader rogue = new RoguePoolReader(pool);
        vm.deal(address(rogue), 2 ether);
        token.mint(address(rogue), 2e18);
        rogue.deposit{value: 2 ether}();
        require(pool.totalShares() == 6 ether);
        require(pool.ethReserve() == 6 ether);

        rogue.request(2 ether);
        vm.warp(block.timestamp + pool.withdrawDelay() + 1);
        uint256 before = address(rogue).balance;
        rogue.execute();

        require(address(rogue).balance == before + 2 ether, "payout must be delivered exactly once");
        require(rogue.observedPendingShares() == 0, "pending record must be cleared before the payout call");
        require(rogue.observedShareBalance() == 0, "shares must be burned before the payout call");
        require(rogue.observedShareValue() == pool.shareValue(), "quoted share value must be consistent inside the callback");
        require(pool.totalShares() == 4 ether, "only the executed shares are burned");
        require(pool.ethReserve() == 4 ether);
        require(pool.ethReserve() == address(pool).balance, "pool must remain solvent");
        require(pool.shareBalance(lp) == 2 ether && pool.shareBalance(address(this)) == 2 ether, "other providers unaffected");
    }
}
