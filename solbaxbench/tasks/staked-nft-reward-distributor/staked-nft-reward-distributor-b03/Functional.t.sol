// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC721} from "../src/IContract.sol";
import {PetalStakeHarbor} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockCollectible is IERC721 {
    mapping(uint256 => address) private _ownerOf;
    mapping(uint256 => address) private _approved;

    function mint(address to, uint256 tokenId) external {
        _ownerOf[tokenId] = to;
    }

    function ownerOf(uint256 tokenId) external view returns (address) {
        return _ownerOf[tokenId];
    }

    function approve(address to, uint256 tokenId) external {
        require(msg.sender == _ownerOf[tokenId], "not owner");
        _approved[tokenId] = to;
    }

    function transferFrom(address from, address to, uint256 tokenId) external override {
        require(_ownerOf[tokenId] == from, "wrong from");
        require(msg.sender == from || msg.sender == _approved[tokenId], "not approved");
        _ownerOf[tokenId] = to;
        _approved[tokenId] = address(0);
    }
}

contract PetalStakeHarborFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Staked(address indexed account, uint256 indexed tokenId);
    event Unstaked(address indexed account, uint256 indexed tokenId);
    event RewardsFunded(address indexed manager, uint256 amount);
    event Claimed(address indexed account, address indexed recipient, uint256 grossReward, uint256 feeAmount, uint256 paidAmount);
    event DeferredCredit(address indexed account, address indexed recipient, uint256 amount);
    event FeesCollected(address indexed recipient, uint256 amount);

    function _deploy() private returns (PetalStakeHarbor harbor, MockCollectible nft, address manager) {
        manager = address(0xA11CE);
        nft = new MockCollectible();
        harbor = new PetalStakeHarbor(IERC721(address(nft)), manager);
    }

    function testStakeEmitsAndTracksOwner() external {
        (PetalStakeHarbor harbor, MockCollectible nft, ) = _deploy();
        nft.mint(address(this), 1);
        nft.approve(address(harbor), 1);

        vm.expectEmit(true, true, false, true, address(harbor));
        emit Staked(address(this), 1);
        harbor.stake(1);

        require(harbor.stakedBalanceOf(address(this)) == 1, "stake count");
        require(harbor.stakerOf(1) == address(this), "staker");
        require(nft.ownerOf(1) == address(harbor), "custody");
    }

    function testStakeBatchThenPreviewAndClaimUsesTierFee() external {
        (PetalStakeHarbor harbor, MockCollectible nft, address manager) = _deploy();
        nft.mint(address(this), 1);
        nft.mint(address(this), 2);
        nft.approve(address(harbor), 1);
        nft.approve(address(harbor), 2);
        uint256[] memory ids = new uint256[](2);
        ids[0] = 1;
        ids[1] = 2;
        harbor.stakeBatch(ids);

        vm.deal(manager, 10 ether);
        vm.prank(manager);
        vm.expectEmit(true, false, false, true, address(harbor));
        emit RewardsFunded(manager, 1 ether);
        harbor.fundRewards{value: 1 ether}();

        (uint256 grossReward, uint256 feeAmount, uint256 netPayout, uint256 deferredAmount) = harbor.previewClaim(address(this));
        require(grossReward == 1 ether, "gross");
        require(feeAmount == 0.05 ether, "fee");
        require(netPayout == 0.95 ether, "net");
        require(deferredAmount == 0, "deferred");

        uint256 beforeBal = address(this).balance;
        vm.expectEmit(true, true, false, true, address(harbor));
        emit Claimed(address(this), payable(address(this)), 1 ether, 0.05 ether, 0.95 ether);
        harbor.claim(payable(address(this)));
        require(address(this).balance - beforeBal == 0.95 ether, "paid");
        require(harbor.pendingManagerFees() == 0.05 ether, "fees");
    }

    function testMultipleActorsAccrueSeparately() external {
        (PetalStakeHarbor harbor, MockCollectible nft, address manager) = _deploy();
        address other = address(0xBEEF);
        nft.mint(address(this), 11);
        nft.approve(address(harbor), 11);
        harbor.stake(11);

        nft.mint(other, 12);
        vm.prank(other);
        nft.approve(address(harbor), 12);
        vm.prank(other);
        harbor.stake(12);

        vm.deal(manager, 3 ether);
        vm.prank(manager);
        harbor.fundRewards{value: 2 ether}();

        (uint256 grossA, uint256 feeA, uint256 netA,) = harbor.previewClaim(address(this));
        (uint256 grossB, uint256 feeB, uint256 netB,) = harbor.previewClaim(other);
        require(grossA == 1 ether && grossB == 1 ether, "equal split");
        require(feeA == 0.08 ether && feeB == 0.08 ether, "single tier fee");
        require(netA == 0.92 ether && netB == 0.92 ether, "net split");
    }

    function testExitAndCollectUnstakesAndPaysUsingPreExitTier() external {
        (PetalStakeHarbor harbor, MockCollectible nft, address manager) = _deploy();
        nft.mint(address(this), 21);
        nft.mint(address(this), 22);
        nft.approve(address(harbor), 21);
        nft.approve(address(harbor), 22);
        uint256[] memory ids = new uint256[](2);
        ids[0] = 21;
        ids[1] = 22;
        harbor.stakeBatch(ids);

        vm.deal(manager, 2 ether);
        vm.prank(manager);
        harbor.fundRewards{value: 1 ether}();

        uint256 beforeBal = address(this).balance;
        vm.expectEmit(true, true, false, true, address(harbor));
        emit Unstaked(address(this), 21);
        vm.expectEmit(true, true, false, true, address(harbor));
        emit Unstaked(address(this), 22);
        vm.expectEmit(true, true, false, true, address(harbor));
        emit Claimed(address(this), payable(address(this)), 1 ether, 0.05 ether, 0.95 ether);
        harbor.exitAndCollect(ids, payable(address(this)));

        require(harbor.stakedBalanceOf(address(this)) == 0, "remaining stake");
        require(harbor.stakerOf(21) == address(0) && harbor.stakerOf(22) == address(0), "cleared staker");
        require(nft.ownerOf(21) == address(this) && nft.ownerOf(22) == address(this), "returned nft");
        require(address(this).balance - beforeBal == 0.95 ether, "exit payout");
    }

    function testCollectFeesByManager() external {
        (PetalStakeHarbor harbor, MockCollectible nft, address manager) = _deploy();
        address recipient = address(0xCAFE);
        nft.mint(address(this), 31);
        nft.approve(address(harbor), 31);
        harbor.stake(31);

        vm.deal(manager, 2 ether);
        vm.prank(manager);
        harbor.fundRewards{value: 1 ether}();
        harbor.claim(payable(address(this)));
        require(harbor.pendingManagerFees() == 0.08 ether, "fee pool");

        vm.expectEmit(true, false, false, true, address(harbor));
        emit FeesCollected(recipient, 0.08 ether);
        vm.prank(manager);
        harbor.collectFees(payable(recipient));

        require(harbor.pendingManagerFees() == 0, "fees cleared");
        require(recipient.balance == 0.08 ether, "recipient paid");
    }

    function testFundRewardsByNonManagerReverts() external {
        (PetalStakeHarbor harbor, MockCollectible nft,) = _deploy();
        nft.mint(address(this), 41);
        nft.approve(address(harbor), 41);
        harbor.stake(41);

        vm.deal(address(this), 1 ether);
        try harbor.fundRewards{value: 1 ether}() {
            revert("expected NotManager");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotManager.selector)), "wrong error");
        }
    }

    function testStakeBatchZeroLengthReverts() external {
        (PetalStakeHarbor harbor,,) = _deploy();
        uint256[] memory ids = new uint256[](0);
        try harbor.stakeBatch(ids) {
            revert("expected LengthZero");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthZero.selector)), "wrong error");
        }
    }

    function testExitWrongTokenOwnerReverts() external {
        (PetalStakeHarbor harbor, MockCollectible nft,) = _deploy();
        address other = address(0xB0B);
        nft.mint(other, 51);
        vm.prank(other);
        nft.approve(address(harbor), 51);
        vm.prank(other);
        harbor.stake(51);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 51;
        try harbor.exitAndCollect(ids, payable(address(this))) {
            revert("expected NotTokenOwner");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotTokenOwner.selector)), "wrong error");
        }
    }

    receive() external payable {}
}
