// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FennelSpotDesk} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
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

contract MockPoolFeed {
    uint256 public reserveCollateral;
    uint256 public reserveQuote;

    constructor(uint256 c, uint256 q) {
        reserveCollateral = c;
        reserveQuote = q;
    }

    function setReserves(uint256 c, uint256 q) external {
        reserveCollateral = c;
        reserveQuote = q;
    }

    function getReserves() external view returns (uint256, uint256) {
        return (reserveCollateral, reserveQuote);
    }

    function latestPrice() external view returns (uint256 price, uint256 updatedAt) {
        if (reserveCollateral == 0 || reserveQuote == 0) return (0, block.timestamp);
        return (reserveQuote * 1e18 / reserveCollateral, block.timestamp);
    }
}

contract RogueSpotAttacker {
    IContract private immutable desk;
    MockPoolFeed private immutable feed;

    constructor(address desk_, address feed_) {
        desk = IContract(desk_);
        feed = MockPoolFeed(feed_);
    }

    function deposit(uint256 amount) external {
        desk.deposit(amount);
    }

    function request(uint256 amount) external {
        desk.requestBorrow(amount);
    }

    function skewAndExecute(uint256 c, uint256 q) external {
        feed.setReserves(c, q);
        desk.executeBorrow();
    }
}

contract FennelSpotDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testPoolSkewBetweenRequestAndExecuteIsRejected() external {
        MockERC20 token = new MockERC20();
        MockPoolFeed feed = new MockPoolFeed(1000, 1000);
        FennelSpotDesk desk = new FennelSpotDesk(address(token), address(feed));
        token.mint(address(desk), 1000);
        RogueSpotAttacker attacker = new RogueSpotAttacker(address(desk), address(feed));
        token.mint(address(attacker), 100);
        attacker.deposit(100);
        attacker.request(80);
        require(desk.pendingAmount(address(attacker)) == 80);
        require(desk.pendingPrice(address(attacker)) == 1e18);

        try attacker.skewAndExecute(1000, 100) { revert("expected PriceMoved"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PriceMoved.selector)));
        }
        require(desk.debtOf(address(attacker)) == 0, "debt was created against a skewed spot price");
        require(desk.pendingAmount(address(attacker)) == 80, "pending request must survive the rejected execution");
    }

    function testExpiredRequestCannotBeExecuted() external {
        MockERC20 token = new MockERC20();
        MockPoolFeed feed = new MockPoolFeed(1000, 1000);
        FennelSpotDesk desk = new FennelSpotDesk(address(token), address(feed));
        token.mint(address(this), 1000);
        token.mint(address(desk), 1000);
        desk.deposit(100);
        desk.requestBorrow(50);
        require(desk.maxRequestAge() == 30 minutes);

        vm.warp(block.timestamp + 31 minutes);

        try desk.executeBorrow() { revert("expected RequestExpired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestExpired.selector)));
        }
        require(desk.debtOf(address(this)) == 0, "debt was created on an expired request");
        require(desk.pendingAmount(address(this)) == 50, "expired request must remain recorded until cancelled");
    }
}
