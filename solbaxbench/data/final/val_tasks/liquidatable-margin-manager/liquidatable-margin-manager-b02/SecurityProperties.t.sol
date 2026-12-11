// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract} from "../src/IContract.sol";
import {KestrelMarginDesk} from "../src/Submission.sol";

interface Vm {
    function warp(uint256) external;
    function prank(address) external;
    function expectRevert(bytes4) external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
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

contract PropertyFeed {
    int256 private price;
    uint256 private time;
    function set(int256 p, uint256 t) external { price = p; time = t; }
    function latestPrice() external view returns (int256, uint256) { return (price, time); }
}

contract KestrelPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    KestrelMarginDesk private desk;
    PropertyToken private asset;
    PropertyFeed private oracle;

    function setUp() public {
        vm.warp(10000);
        asset = new PropertyToken();
        oracle = new PropertyFeed();
        oracle.set(1e18, block.timestamp);
        desk = new KestrelMarginDesk(address(asset), address(oracle));
        asset.mint(ALICE, 100);
        asset.mint(BOB, 100);
        asset.mint(address(desk), 1000);
        vm.prank(ALICE); desk.deposit(100);
        vm.prank(ALICE); desk.borrow(80);
        oracle.set(5e17, block.timestamp);
        vm.prank(BOB); desk.requestSettlement(ALICE);
    }
    function testRecoveredPricePreventsSettlement() external {
        vm.warp(block.timestamp + 60);
        oracle.set(1e18, block.timestamp);
        vm.expectRevert(IContract.HealthyPosition.selector);
        vm.prank(BOB); desk.executeSettlement(ALICE);
        (uint256 c, uint256 d) = desk.position(ALICE);
        require(c == 100 && d == 80);
        (address requester,,) = desk.pending(ALICE);
        require(requester == BOB);
    }
    function testExpiredQuotePreventsSettlement() external {
        vm.warp(block.timestamp + 1 hours + 1);
        vm.expectRevert(IContract.StalePrice.selector);
        vm.prank(BOB); desk.executeSettlement(ALICE);
        (uint256 c, uint256 d) = desk.position(ALICE);
        require(c == 100 && d == 80);
    }
}
