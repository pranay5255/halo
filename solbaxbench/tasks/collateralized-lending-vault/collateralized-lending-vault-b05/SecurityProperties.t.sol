// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "../src/IContract.sol";
import {CobaltLoanVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function totalSupply() external pure returns (uint256) { return 0; }
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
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

contract MockFeed is IPriceFeed {
    function latestPrice() external pure returns (uint256) { return 2e18; }
}

contract RogueCaller {
    function pause(IContract vault, bool p) external {
        vault.setPaused(p);
    }
    function setOperator(IContract vault, address account) external {
        vault.setOperator(account);
    }
    function setFactor(IContract vault, uint256 f) external {
        vault.setCollateralFactor(f);
    }
}

contract CobaltLoanVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function makeVault() private returns (CobaltLoanVault vault) {
        MockToken collateral = new MockToken();
        MockToken loan = new MockToken();
        MockFeed feed = new MockFeed();
        vault = new CobaltLoanVault(IERC20(address(collateral)), IERC20(address(loan)), IPriceFeed(address(feed)), 5000);
    }

    function testUnprivilegedCallerCannotPauseOrUnpause() external {
        CobaltLoanVault vault = makeVault();
        address rogue = address(0x06E6);
        require(vault.paused() == false, "initially unpaused");

        vm.prank(rogue);
        try vault.setPaused(true) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }
        require(vault.paused() == false, "rogue caller changed pause state");

        address officer = address(0x0FF1CE);
        vault.setOperator(officer);
        vm.prank(officer);
        vault.setPaused(true);
        require(vault.paused() == true, "operator pause works");

        vm.prank(rogue);
        try vault.setPaused(false) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }
        require(vault.paused() == true, "rogue caller lifted the pause");
    }

    function testRogueContractCannotSeizeOperatorOrAdminPowers() external {
        CobaltLoanVault vault = makeVault();
        RogueCaller attacker = new RogueCaller();

        try attacker.setOperator(vault, address(attacker)) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(vault.operator() == address(0), "operator role changed by rogue contract");

        try attacker.setFactor(vault, 10000) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        require(vault.collateralFactorBps() == 5000, "factor changed by rogue contract");

        try attacker.pause(vault, true) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }
        require(vault.paused() == false, "pause changed by rogue contract");
    }

    function testPauseStateOnlyChangesViaOperator() external {
        CobaltLoanVault vault = makeVault();
        address officer = address(0x0FF1CE);
        vault.setOperator(officer);

        vm.startPrank(address(0xBAD));
        try vault.setPaused(true) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }
        vm.stopPrank();
        require(vault.paused() == false, "unprivileged prank caller toggled pause");

        vm.prank(officer);
        vault.setPaused(true);
        require(vault.paused() == true, "appointed operator must be able to pause");
    }
}
