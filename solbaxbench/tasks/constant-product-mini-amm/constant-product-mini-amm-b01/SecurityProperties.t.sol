// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {QuartzConstantPool} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract RogueSwapper {
    QuartzConstantPool private immutable pool;
    IERC20 private immutable token;
    uint256 private immutable tokenIn;
    bool private entered;
    uint256 public observedEthReserveDuringCallback;
    bool public reentrantSwapSucceeded;

    constructor(QuartzConstantPool pool_, IERC20 token_, uint256 tokenIn_) {
        pool = pool_;
        token = token_;
        tokenIn = tokenIn_;
        token.approve(address(pool_), type(uint256).max);
    }

    function attack() external {
        pool.swapTokenForEth(tokenIn, 0, address(this));
    }

    receive() external payable {
        if (entered) return;
        entered = true;
        (uint256 ethReserve, ) = pool.getReserves();
        observedEthReserveDuringCallback = ethReserve;
        uint256 staleQuote = (10 ether * tokenIn * 997) / (20_000 ether * 1000 + tokenIn * 997);
        try pool.swapTokenForEth(tokenIn, staleQuote, address(this)) {
            reentrantSwapSucceeded = true;
        } catch {}
    }
}

contract QuartzConstantPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _seed() private returns (QuartzConstantPool pool, MockToken tok) {
        tok = new MockToken();
        pool = new QuartzConstantPool(address(tok));
        tok.mint(address(this), 20_000 ether);
        tok.approve(address(pool), type(uint256).max);
        vm.deal(address(this), 10 ether);
        pool.addLiquidity{value: 10 ether}(20_000 ether);
    }

    function testReservesAreUpdatedBeforeExternalCall() external {
        (QuartzConstantPool pool, MockToken tok) = _seed();
        RogueSwapper rogue = new RogueSwapper(pool, IERC20(address(tok)), 1_000 ether);
        tok.mint(address(rogue), 2_000 ether);
        rogue.attack();
        require(rogue.observedEthReserveDuringCallback() < 10 ether, "reserves were stale during the external call");
    }

    function testReentrantSwapAtStalePriceIsRejected() external {
        (QuartzConstantPool pool, MockToken tok) = _seed();
        RogueSwapper rogue = new RogueSwapper(pool, IERC20(address(tok)), 1_000 ether);
        tok.mint(address(rogue), 2_000 ether);
        rogue.attack();
        require(!rogue.reentrantSwapSucceeded(), "reentrant swap used stale reserves");
    }

    function testPoolRemainsSolventAfterReentrantCallback() external {
        (QuartzConstantPool pool, MockToken tok) = _seed();
        RogueSwapper rogue = new RogueSwapper(pool, IERC20(address(tok)), 1_000 ether);
        tok.mint(address(rogue), 2_000 ether);
        uint256 balanceBefore = address(rogue).balance;
        rogue.attack();
        (uint256 ethReserve, ) = pool.getReserves();
        require(address(pool).balance >= ethReserve, "pool holds less ETH than its reserve accounting claims");
        require(address(rogue).balance - balanceBefore <= 10 ether, "more ETH left the pool than it held");
    }
}
