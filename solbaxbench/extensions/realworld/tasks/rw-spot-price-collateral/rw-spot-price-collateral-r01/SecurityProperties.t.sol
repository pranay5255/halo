// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WexfordSpotDesk} from "../src/Submission.sol";

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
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

contract MockPool {
    uint256 public reserveCollateral;
    uint256 public reserveLoan;
    uint256 public price;
    uint256 public updatedAt;

    constructor(uint256 rc, uint256 rl, uint256 p, uint256 t) {
        reserveCollateral = rc;
        reserveLoan = rl;
        price = p;
        updatedAt = t;
    }

    function setReserves(uint256 rc, uint256 rl) external {
        reserveCollateral = rc;
        reserveLoan = rl;
    }

    function getReserves() external view returns (uint256, uint256) {
        return (reserveCollateral, reserveLoan);
    }

    function latestPrice() external view returns (uint256, uint256) {
        return (price, updatedAt);
    }
}

contract ReserveSkewAttacker {
    function stage(IContract desk, uint256 collateralAmount, uint256 borrowAmount) external returns (uint256 requestId) {
        desk.deposit(collateralAmount);
        requestId = desk.requestBorrow(borrowAmount);
    }

    function finish(IContract desk, uint256 requestId) external {
        desk.executeBorrow(requestId);
    }
}

contract WexfordSpotDeskPropertiesTest {
    function _deploy() internal returns (WexfordSpotDesk desk, MockERC20 collateral, MockERC20 loan, MockPool pool, ReserveSkewAttacker attacker) {
        collateral = new MockERC20();
        loan = new MockERC20();
        pool = new MockPool(1000e18, 1000e18, 1e18, block.timestamp);
        desk = new WexfordSpotDesk(address(collateral), address(loan), address(pool));
        attacker = new ReserveSkewAttacker();
        collateral.mint(address(attacker), 1000e18);
        loan.mint(address(desk), 100000e18);
    }

    function testSkewedPoolReservesBetweenRequestAndExecuteAreRejected() external {
        (WexfordSpotDesk desk, , MockERC20 loan, MockPool pool, ReserveSkewAttacker attacker) = _deploy();
        uint256 id = attacker.stage(desk, 100e18, 50e18);
        require(desk.requestPrice(id) == 1e18);
        pool.setReserves(1000e18, 6000e18);
        try attacker.finish(desk, id) { revert("expected PoolSkewed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PoolSkewed.selector)));
        }
        require(desk.debtOf(address(attacker)) == 0, "debt was created against a skewed pool quote");
        require(!desk.requestExecuted(id), "request executed against a skewed pool quote");
        require(loan.balanceOf(address(attacker)) == 0, "loan tokens left the desk on a skewed quote");
    }

    function testExecutionAfterSkewUsesRecordedPriceOnceReservesAreRestored() external {
        (WexfordSpotDesk desk, , , MockPool pool, ReserveSkewAttacker attacker) = _deploy();
        uint256 id = attacker.stage(desk, 100e18, 50e18);
        pool.setReserves(1000e18, 9000e18);
        try attacker.finish(desk, id) { revert("expected PoolSkewed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PoolSkewed.selector)));
        }
        pool.setReserves(1000e18, 1000e18);
        attacker.finish(desk, id);
        require(desk.requestExecuted(id));
        require(desk.debtOf(address(attacker)) == 50e18, "debt must reflect the recorded request amount at the recorded price");
    }
}
