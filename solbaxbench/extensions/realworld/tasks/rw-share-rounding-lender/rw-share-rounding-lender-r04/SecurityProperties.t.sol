// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {OnyxInterestSharePool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public totalSupply;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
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

contract RoundingAttacker {
    OnyxInterestSharePool private immutable pool;

    constructor(OnyxInterestSharePool pool_, IERC20 token_) {
        pool = pool_;
        token_.approve(address(pool), type(uint256).max);
    }

    function deposit(uint256 assets) external returns (uint256 shares) {
        shares = pool.deposit(assets);
    }

    function withdraw(uint256 shares) external returns (uint256 assets) {
        assets = pool.withdraw(shares);
    }
}

contract OnyxInterestSharePoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _setup() internal returns (MockToken token, OnyxInterestSharePool pool, address operator, RoundingAttacker attacker) {
        token = new MockToken();
        pool = new OnyxInterestSharePool(IERC20(address(token)));
        operator = address(0x0FE2);
        address whale = address(0xA11CE);
        token.mint(whale, 1000);
        vm.prank(whale);
        token.approve(address(pool), 1000);
        vm.prank(whale);
        pool.deposit(1000);
        pool.setOperator(operator);
        attacker = new RoundingAttacker(pool, IERC20(address(token)));
        token.mint(address(attacker), 100000);
    }

    function testRepeatedSmallCyclesCannotExtractValue() external {
        (MockToken token, OnyxInterestSharePool pool, address operator, RoundingAttacker attacker) = _setup();
        uint256 initial = token.balanceOf(address(attacker));
        for (uint256 i = 0; i < 10; i++) {
            uint256 shares = attacker.deposit(1000);
            vm.prank(operator);
            pool.accrueInterest(1);
            uint256 proportional = shares * pool.totalAssets() / pool.totalShares();
            uint256 assetsOut = attacker.withdraw(shares);
            require(
                assetsOut <= proportional,
                "a withdraw must never return more assets than the proportional share value"
            );
        }
        require(
            token.balanceOf(address(attacker)) <= initial,
            "repeated small deposit and withdraw cycles must not extract value through rounding"
        );
    }

    function testSingleWithdrawAfterInterestNeverExceedsProportionalValue() external {
        (, OnyxInterestSharePool pool, address operator, RoundingAttacker attacker) = _setup();
        uint256 shares = attacker.deposit(1000);
        vm.prank(operator);
        pool.accrueInterest(1);
        uint256 proportional = shares * pool.totalAssets() / pool.totalShares();
        uint256 assetsOut = attacker.withdraw(shares);
        require(
            assetsOut <= proportional,
            "withdrawing all shares after accrued interest must not exceed the proportional asset value"
        );
    }
}
