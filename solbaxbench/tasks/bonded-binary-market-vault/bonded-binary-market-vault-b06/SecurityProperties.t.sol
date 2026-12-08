// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {NimbusOutcomeVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) private balances;
    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }
    function approve(address, uint256) external pure returns (bool) {
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balances[msg.sender] >= amount, "insufficient");
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balances[from] >= amount, "insufficient");
        balances[from] -= amount;
        balances[to] += amount;
        return true;
    }
    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract RogueRelayer {
    function batch(NimbusOutcomeVault vault, address[] calldata accounts, bool[] calldata outcomes, uint256[] calldata shares) external {
        vault.redeemBatch(accounts, outcomes, shares);
    }
}

contract NimbusOutcomeVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testUnprivilegedCallerCannotBatchRedeem() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        address alice = address(0xA11CE);
        token.mint(alice, 1000);
        vm.prank(alice);
        vault.deposit(500);
        address officer = address(0x0FF1CE);
        vault.setOperator(officer);
        vm.prank(officer);
        vault.settle(true);

        address rogue = address(0x06E6);
        address[] memory accounts = new address[](1);
        accounts[0] = alice;
        bool[] memory outcomes = new bool[](1);
        outcomes[0] = true;
        uint256[] memory shares = new uint256[](1);
        shares[0] = 500;

        vm.prank(rogue);
        try vault.redeemBatch(accounts, outcomes, shares) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }

        require(vault.yesShares(alice) == 500, "shares burned by unprivileged caller");
        require(vault.totalCollateral() == 500, "collateral moved by unprivileged caller");
        require(token.balanceOf(rogue) == 0, "rogue received payout");
    }

    function testRogueContractCannotBatchRedeemForOthers() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        address alice = address(0xA11CE);
        token.mint(alice, 1000);
        vm.prank(alice);
        vault.deposit(400);
        address officer = address(0x0FF1CE);
        vault.setOperator(officer);
        vm.prank(officer);
        vault.settle(false);

        RogueRelayer rogue = new RogueRelayer();
        address[] memory accounts = new address[](1);
        accounts[0] = alice;
        bool[] memory outcomes = new bool[](1);
        outcomes[0] = false;
        uint256[] memory shares = new uint256[](1);
        shares[0] = 400;

        try rogue.batch(vault, accounts, outcomes, shares) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }

        require(vault.noShares(alice) == 400, "shares burned by rogue contract");
        require(vault.totalCollateral() == 400, "collateral drained by rogue contract");
    }

    function testOnlyOperatorCanSettleAndOnlyAdminCanSetOperator() external {
        MockToken token = new MockToken();
        NimbusOutcomeVault vault = new NimbusOutcomeVault(address(token));
        address rogue = address(0x06E6);

        vm.prank(rogue);
        try vault.setOperator(rogue) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }

        vm.prank(rogue);
        try vault.settle(true) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }

        require(vault.operator() != rogue, "operator role changed by unprivileged caller");
        require(vault.settled() == false, "market settled by unprivileged caller");
    }
}
