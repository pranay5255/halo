// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {TideMerkleCapAirdrop} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address sender) external;
}

contract MockToken is IERC20 {
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function approve(address spender, uint256 amount) external override returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
        if (balances[msg.sender] < amount) return false;
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external override returns (bool) {
        if (balances[from] < amount) return false;
        if (allowances[from][msg.sender] < amount) return false;
        allowances[from][msg.sender] -= amount;
        balances[from] -= amount;
        balances[to] += amount;
        return true;
    }
}

contract TideMerkleCapAirdropFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event MerkleRootUpdated(bytes32 root);
    event PerAccountCapUpdated(uint256 cap);
    event Funded(address indexed from, uint256 amount);
    event Claimed(address indexed account, uint256 amount);

    function _leaf(address account, uint256 allocation) internal pure returns (bytes32) {
        return keccak256(abi.encodePacked(account, allocation));
    }

    function _newToken() internal returns (MockToken) {
        return new MockToken();
    }

    function testConstructorAndConfig() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 1000);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 500);
        require(distributor.admin() == address(this));
        require(distributor.token() == address(token));
        require(distributor.merkleRoot() == root);
        require(distributor.perAccountCap() == 500);
        require(distributor.claimed(address(this)) == 0);
    }

    function testConstructorRejectsZeroTokenAndZeroRoot() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 1000);
        try new TideMerkleCapAirdrop(address(0), root, 500) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
        try new TideMerkleCapAirdrop(address(token), bytes32(0), 500) { revert("expected ZeroRoot"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroRoot.selector)));
        }
    }

    function testAdminUpdatesRootAndCap() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 1000);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 500);
        bytes32 newRoot = _leaf(address(0xA11CE), 2000);
        vm.expectEmit(false, false, false, true, address(distributor));
        emit MerkleRootUpdated(newRoot);
        distributor.setMerkleRoot(newRoot);
        require(distributor.merkleRoot() == newRoot);

        vm.expectEmit(false, false, false, true, address(distributor));
        emit PerAccountCapUpdated(750);
        distributor.setPerAccountCap(750);
        require(distributor.perAccountCap() == 750);
    }

    function testSetMerkleRootRejectsZeroRoot() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 1000);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 500);
        try distributor.setMerkleRoot(bytes32(0)) { revert("expected ZeroRoot"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroRoot.selector)));
        }
    }

    function testFundPullsTokensAndEmits() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 1000);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 500);
        token.mint(address(this), 1000);
        token.approve(address(distributor), 1000);
        vm.expectEmit(true, false, false, true, address(distributor));
        emit Funded(address(this), 1000);
        distributor.fund(1000);
        require(token.balanceOf(address(distributor)) == 1000);
        require(token.balanceOf(address(this)) == 0);
    }

    function testFundZeroAmountReverts() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 1000);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 500);
        try distributor.fund(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testFundTransferFailureReverts() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 1000);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 500);
        token.mint(address(this), 1000);
        try distributor.fund(1000) { revert("expected TransferFailed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TransferFailed.selector)));
        }
    }

    function testClaimSingleLeafTransfersAndEmits() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 1000);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 500);
        token.mint(address(this), 1000);
        token.approve(address(distributor), 1000);
        distributor.fund(1000);

        bytes32[] memory proof = new bytes32[](0);
        vm.expectEmit(true, false, false, true, address(distributor));
        emit Claimed(address(this), 400);
        distributor.claim(1000, 400, proof);
        require(distributor.claimed(address(this)) == 400);
        require(token.balanceOf(address(this)) == 400);
        require(token.balanceOf(address(distributor)) == 600);
    }

    function testClaimByOtherActor() external {
        MockToken token = _newToken();
        address actor = address(0xA11CE);
        bytes32 root = _leaf(actor, 700);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 1000);
        token.mint(address(this), 1000);
        token.approve(address(distributor), 1000);
        distributor.fund(1000);

        bytes32[] memory proof = new bytes32[](0);
        vm.expectEmit(true, false, false, true, address(distributor));
        emit Claimed(actor, 300);
        vm.prank(actor);
        distributor.claim(700, 300, proof);
        require(distributor.claimed(actor) == 300);
        require(token.balanceOf(actor) == 300);
    }

    function testClaimZeroAmountReverts() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 1000);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 500);
        bytes32[] memory proof = new bytes32[](0);
        try distributor.claim(1000, 0, proof) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }

    function testClaimInvalidProofReverts() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 1000);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 500);
        bytes32[] memory proof = new bytes32[](0);
        try distributor.claim(999, 100, proof) { revert("expected InvalidMerkleProof"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidMerkleProof.selector)));
        }
    }

    function testClaimAllocationExceededReverts() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 100);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 1000);
        token.mint(address(this), 1000);
        token.approve(address(distributor), 1000);
        distributor.fund(1000);
        bytes32[] memory proof = new bytes32[](0);
        distributor.claim(100, 60, proof);
        try distributor.claim(100, 50, proof) { revert("expected AllocationExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AllocationExceeded.selector)));
        }
        require(distributor.claimed(address(this)) == 60);
        require(token.balanceOf(address(this)) == 60);
    }

    function testClaimCapExceededReverts() external {
        MockToken token = _newToken();
        bytes32 root = _leaf(address(this), 1000);
        TideMerkleCapAirdrop distributor = new TideMerkleCapAirdrop(address(token), root, 100);
        token.mint(address(this), 1000);
        token.approve(address(distributor), 1000);
        distributor.fund(1000);
        bytes32[] memory proof = new bytes32[](0);
        distributor.claim(1000, 80, proof);
        try distributor.claim(1000, 30, proof) { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)));
        }
        require(distributor.claimed(address(this)) == 80);
        require(token.balanceOf(address(this)) == 80);
    }
}
